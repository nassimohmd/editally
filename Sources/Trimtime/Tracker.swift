import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// How today's total appears next to the menu-bar icon.
enum MenuBarDisplay: String, CaseIterable, Identifiable {
    case off, rounded, full, decimal
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Off (icon only)"
        case .rounded: return "Rounded (2h)"
        case .full: return "Full (2h 05m)"
        case .decimal: return "Decimal (2.1h)"
        }
    }
}

/// Turns detections into sessions. Runs a light check every few seconds:
/// which editor is in front, which project it has open, and whether you're still active.
@MainActor
final class Tracker: ObservableObject {
    @Published private(set) var current: Detection?
    @Published private(set) var status: Status = .waiting
    @Published private(set) var todayTotals: [ProjectTotal] = []
    @Published private(set) var weekTotals: [ProjectTotal] = []
    @Published private(set) var accessibilityTrusted = false
    @Published private(set) var errorMessage: String?
    /// Bumped whenever stored data changes, so open windows reload.
    @Published private(set) var dataVersion = 0
    /// Project keys by all-time total, for stable project colours (see `Theme.color`).
    @Published private(set) var projectOrder: [String] = []
    @Published var isPaused = false { didSet { tick() } }
    /// The app whose time is being counted, or the enabled editor in front. Drives the menu-bar icon.
    @Published private(set) var iconEditor: Editor?
    /// Name of what's in front while a switch waits out the minimum session length.
    @Published private(set) var switchingTo: String?
    /// One quiet line explaining why detection isn't working, if we know.
    @Published private(set) var diagnostic: Diagnostic?

    struct Diagnostic: Equatable {
        var message: String
        var fixesWithAccessibility: Bool
    }

    enum Status: Equatable { case waiting, noProject, tracking, idle, locked, paused }

    let interval: TimeInterval = 5
    /// Sessions shorter than this are dropped (a quick click through an editor).
    let discardShorterThan: TimeInterval = 10
    /// How long an editor may sit with no project (Resolve's Project Manager flashing up,
    /// a project loading) before the session ends.
    let noProjectGrace: TimeInterval = 15

    private struct Target: Equatable {
        var editor: Editor
        var key: String
        var name: String
    }

    private(set) var store: Store?
    private var openSession: (id: Int64, target: Target, start: Date)?
    /// Something other than the open session is in front, since `since`. `target` is nil
    /// when an editor is in front with no project open.
    private var pending: (target: Target?, since: Date)?
    private var lastTick = Date.distantPast
    private var screenLocked = false
    private var timer: Timer?

    // MARK: Settings (UserDefaults)

    var idleThreshold: TimeInterval {
        get { let v = UserDefaults.standard.double(forKey: "idleThreshold"); return v > 0 ? v : 300 }
        set { UserDefaults.standard.set(newValue, forKey: "idleThreshold"); objectWillChange.send() }
    }

    var menuBarDisplay: MenuBarDisplay {
        get {
            // Icon only unless the user turns on today's total in Settings.
            UserDefaults.standard.string(forKey: "menuBarStyle").flatMap(MenuBarDisplay.init(rawValue:)) ?? .off
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "menuBarStyle"); objectWillChange.send() }
    }

    /// When you switch to another app or project, it must stay in front this long before a
    /// new session starts. Shorter visits stay in the current session. 0 switches at once.
    var minimumSessionLength: TimeInterval {
        get { UserDefaults.standard.object(forKey: "minimumSessionLength") as? Double ?? 180 }
        set { UserDefaults.standard.set(newValue, forKey: "minimumSessionLength"); objectWillChange.send() }
    }

    func isEnabled(_ editor: Editor) -> Bool {
        !(UserDefaults.standard.stringArray(forKey: "disabledEditors") ?? []).contains(editor.rawValue)
    }

    func setEnabled(_ editor: Editor, _ enabled: Bool) {
        var disabled = Set(UserDefaults.standard.stringArray(forKey: "disabledEditors") ?? [])
        if enabled { disabled.remove(editor.rawValue) } else { disabled.insert(editor.rawValue) }
        UserDefaults.standard.set(disabled.sorted(), forKey: "disabledEditors")
        objectWillChange.send()
        tick()
    }

    /// Daily goal in hours; 0 means off.
    var dailyGoalHours: Double {
        get { UserDefaults.standard.double(forKey: "dailyGoalHours") }
        set { UserDefaults.standard.set(newValue, forKey: "dailyGoalHours"); objectWillChange.send() }
    }

    // MARK: Setup

    /// One-time copy of settings saved under the app's earlier name, Editally.
    private static func migrateSettingsFromOldName() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromEditally") else { return }
        defaults.set(true, forKey: "migratedFromEditally")
        guard let old = UserDefaults(suiteName: "io.github.nassimohmd.editally")?
                .persistentDomain(forName: "io.github.nassimohmd.editally") else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
    }


    /// Editally and Trimtime would both count the same time, and its history has to be complete before it's copied.
    private static func quitOldVersions() {
        let old = ["io.github.nassimohmd.editally", "io.github.nassim.editortime"]
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        old.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, old.contains(where: { kill($0.processIdentifier, 0) == 0 }) { usleep(50_000) }
    }

    init() {
        Self.migrateSettingsFromOldName()
        Self.quitOldVersions()
        do { store = try Store() } catch { errorMessage = error.localizedDescription }
        if let problem = store?.importProblem { errorMessage = problem }
        accessibilityTrusted = Detector.accessibilityTrusted(prompt: true)

        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 1

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.closeSession() }
            }
        }
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }

        // Screen lock stops the clock at once instead of waiting for the idle timer.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked = true; self?.closeSession(); self?.status = .locked }
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked = false; self?.tick() }
        }
        refresh()
        TeamSync.shared.start(store: store)
    }

    #if TESTS
    /// Shows stored data without tracking anything.
    init(preview store: Store) { self.store = store; refresh() }
    #endif

    // MARK: The loop

    func tick() {
        let now = Date()
        accessibilityTrusted = Detector.accessibilityTrusted(prompt: false)
        defer { lastTick = now; refresh() }

        if isPaused { closeSession(); status = .paused; current = nil; diagnostic = nil; return }
        if screenLocked { closeSession(); status = .locked; return }

        let front = Detector.detectFrontmost()
        diagnostic = makeDiagnostic(front)
        guard let detection = front, isEnabled(detection.editor) else {
            closeSession(); current = nil; status = .waiting; return
        }
        current = detection

        var target: Target?
        if var project = detection.project {
            // A name-only detection reuses the existing project with that name, so one project doesn't split in two.
            if project.nameOnly, let known = store?.findProjectKey(editor: detection.editor.rawValue, name: project.name) {
                project.key = known
            }
            target = Target(editor: detection.editor, key: project.key, name: project.name)
        }

        // Editor open but no project (Project Manager, home screen) and nothing running: nothing is recorded.
        if target == nil && openSession == nil { status = .noProject; return }

        let idle = Detector.idleSeconds()
        if idle >= idleThreshold {
            if let open = openSession, pending == nil {   // trim back to the last input
                store?.extendSession(id: open.id, to: max(open.start, now.addingTimeInterval(-idle)))
            }
            closeSession(); status = .idle; return
        }

        // A long gap between checks (sleep, a stall) ends the session.
        if openSession != nil && now.timeIntervalSince(lastTick) >= interval * 3 { closeSession() }

        guard let open = openSession else {
            if let target { start(target, at: now) }
            status = .tracking
            return
        }

        if target == open.target {
            // Still on the same project, or back from a short visit elsewhere: carry on.
            store?.extendSession(id: open.id, to: now)
            pending = nil
            status = .tracking
            return
        }

        // Something else is in front. Wait before acting, so a quick look doesn't split the session.
        if pending == nil || pending?.target != target { pending = (target, now) }
        let since = pending?.since ?? now
        let held = now.timeIntervalSince(since)

        if let target {
            guard held >= minimumSessionLength else { status = .tracking; return }
            // The switch held: the new session gets the time since the switch.
            store?.extendSession(id: open.id, to: max(open.start, since))
            closeSession()
            start(target, at: since)
            if let id = openSession?.id { store?.extendSession(id: id, to: now) }
            status = .tracking
        } else {
            guard held >= noProjectGrace else { status = .tracking; return }
            store?.extendSession(id: open.id, to: max(open.start, since))
            closeSession()
            status = .noProject
        }
    }

    private func start(_ target: Target, at date: Date) {
        if let id = store?.startSession(editor: target.editor.rawValue, projectKey: target.key,
                                        projectName: target.name, at: date) {
            openSession = (id, target, date)
        }
    }

    func closeSession() {
        pending = nil
        guard openSession != nil else { return }
        openSession = nil
        store?.pruneShortSessions(minimum: discardShorterThan, before: Date())
    }

    private func updateIndicators() {
        iconEditor = openSession?.target.editor ?? current?.editor
        if let pending, openSession != nil, let target = pending.target {
            switchingTo = "\(target.name) · \(target.editor.shortName)"
        } else {
            switchingTo = nil
        }
    }

    private func makeDiagnostic(_ detection: Detection?) -> Diagnostic? {
        if let detection {
            if !isEnabled(detection.editor) {
                return Diagnostic(message: "\(detection.editor.shortName) tracking is off in Settings", fixesWithAccessibility: false)
            }
            if let problem = detection.problem {
                return Diagnostic(message: problem, fixesWithAccessibility: !accessibilityTrusted)
            }
        }
        if !accessibilityTrusted {
            let blocked = Editor.allCases.filter { $0.needsAccessibility && $0.isInstalled && isEnabled($0) }
            if !blocked.isEmpty {
                let names = blocked.map(\.shortName).joined(separator: " and ")
                return Diagnostic(message: "Accessibility is off, so \(names) can't be read", fixesWithAccessibility: true)
            }
        }
        return nil
    }

    // MARK: Totals

    func refresh() {
        updateIndicators()
        guard let store else { return }
        let cal = Calendar.current
        let now = Date()
        todayTotals = store.totals(since: cal.startOfDay(for: now))
        let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? cal.startOfDay(for: now)
        weekTotals = store.totals(since: weekStart)
        let order = store.projects().sorted { $0.seconds > $1.seconds }.map(\.key)
        if order != projectOrder { projectOrder = order }
    }

    func color(forProject key: String) -> Color { Theme.color(forProject: key, order: projectOrder) }

    /// Call after any manual change to stored data (rename, merge, edit a session).
    func dataChanged() {
        closeSession()      // the open session may have been edited or deleted
        refresh()
        dataVersion += 1
        TeamSync.shared.syncSoon()
    }

    var todaySeconds: TimeInterval { todayTotals.reduce(0) { $0 + $1.seconds } }
    var weekSeconds: TimeInterval { weekTotals.reduce(0) { $0 + $1.seconds } }

    var currentProjectName: String? {
        guard let open = openSession else { return current?.project?.name }
        let key = store?.effectiveKey(for: open.target.key) ?? open.target.key
        return todayTotals.first(where: { $0.key == key })?.name ?? current?.project?.name
    }

    var menuBarText: String? {
        let secs = todaySeconds
        guard secs >= 60 else { return nil }
        switch menuBarDisplay {
        case .off: return nil
        case .full: return formatDuration(secs)
        case .decimal: return String(format: "%.1fh", secs / 3600)
        case .rounded:
            // Rounds down, so it never overstates: 45m, then 1h, 2h, 3h…
            return secs < 3600 ? "\(Int(secs / 60))m" : "\(Int(secs / 3600))h"
        }
    }

    // MARK: Actions

    func exportCSV() {
        guard let store else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let url = downloads.appendingPathComponent("Trimtime-\(f.string(from: Date())).csv")
        do {
            try store.exportCSV(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            errorMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    func revealData() {
        guard let store else { return }
        NSWorkspace.shared.activateFileViewerSelecting([store.url])
    }

    func openAccessibilitySettings() {
        _ = Detector.accessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                errorMessage = "Launch at login: \(error.localizedDescription)"
            }
            objectWillChange.send()
        }
    }
}

func formatDuration(_ seconds: TimeInterval) -> String {
    let total = Int(seconds.rounded())
    let h = total / 3600, m = (total % 3600) / 60
    if h > 0 { return "\(h)h \(String(format: "%02d", m))m" }
    if m > 0 { return "\(m)m" }
    return total > 0 ? "<1m" : "0m"
}

/// Adds a folder hint to names that appear more than once in a list.
func disambiguatedNames(_ items: [(key: String, name: String)]) -> [String: String] {
    var counts: [String: Int] = [:]
    for item in items { counts[item.name, default: 0] += 1 }
    var result: [String: String] = [:]
    for item in items {
        if counts[item.name, default: 0] > 1, let hint = locationHint(forKey: item.key) {
            result[item.key] = "\(item.name) (\(hint))"
        } else {
            result[item.key] = item.name
        }
    }
    return result
}
