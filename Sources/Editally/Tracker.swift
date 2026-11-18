import AppKit
import Combine
import ServiceManagement

enum MenuBarDisplay: String, CaseIterable, Identifiable {
    case todayTotal, currentProject, iconOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .todayTotal: return "Today's total"
        case .currentProject: return "Current project's time today"
        case .iconOnly: return "Icon only"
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
    @Published var isPaused = false { didSet { if isPaused { closeSession() }; refresh() } }

    enum Status: Equatable { case waiting, noProject, tracking, idle, locked, paused }

    let interval: TimeInterval = 5
    /// Sessions shorter than this are dropped (a quick click through an editor).
    let minimumSession: TimeInterval = 10

    private(set) var store: Store?
    private var openSession: (id: Int64, editor: Editor, key: String, start: Date)?
    private var lastTick = Date.distantPast
    private var screenLocked = false
    private var timer: Timer?

    // MARK: Settings (UserDefaults)

    var idleThreshold: TimeInterval {
        get { let v = UserDefaults.standard.double(forKey: "idleThreshold"); return v > 0 ? v : 300 }
        set { UserDefaults.standard.set(newValue, forKey: "idleThreshold"); objectWillChange.send() }
    }

    var menuBarDisplay: MenuBarDisplay {
        get { MenuBarDisplay(rawValue: UserDefaults.standard.string(forKey: "menuBarDisplay") ?? "") ?? .todayTotal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "menuBarDisplay"); objectWillChange.send() }
    }

    /// Daily goal in hours; 0 means off.
    var dailyGoalHours: Double {
        get { UserDefaults.standard.double(forKey: "dailyGoalHours") }
        set { UserDefaults.standard.set(newValue, forKey: "dailyGoalHours"); objectWillChange.send() }
    }

    // MARK: Setup

    init() {
        do { store = try Store() } catch { errorMessage = error.localizedDescription }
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
    }

    // MARK: The loop

    func tick() {
        let now = Date()
        accessibilityTrusted = Detector.accessibilityTrusted(prompt: false)
        defer { lastTick = now; refresh() }

        if isPaused { closeSession(); status = .paused; current = nil; return }
        if screenLocked { closeSession(); status = .locked; return }

        guard let detection = Detector.detectFrontmost() else {
            closeSession(); current = nil; status = .waiting; return
        }
        current = detection

        guard var project = detection.project else {
            // Editor open but no project (Project Manager, home screen): nothing is recorded.
            closeSession(); status = .noProject; return
        }
        // A name-only detection reuses the existing project with that name, so one project doesn't split in two.
        if project.nameOnly, let known = store?.findProjectKey(editor: detection.editor.rawValue, name: project.name) {
            project.key = known
        }

        let idle = Detector.idleSeconds()
        if idle >= idleThreshold {
            if let open = openSession {   // trim back to the last input
                store?.extendSession(id: open.id, to: max(open.start, now.addingTimeInterval(-idle)))
            }
            closeSession(); status = .idle; return
        }

        status = .tracking
        let continuous = now.timeIntervalSince(lastTick) < interval * 3
        if let open = openSession, open.editor == detection.editor, open.key == project.key, continuous {
            store?.extendSession(id: open.id, to: now)
        } else {
            closeSession()
            if let id = store?.startSession(editor: detection.editor.rawValue, projectKey: project.key,
                                            projectName: project.name, at: now) {
                openSession = (id, detection.editor, project.key, now)
            }
        }
    }

    func closeSession() {
        guard openSession != nil else { return }
        openSession = nil
        store?.pruneShortSessions(minimum: minimumSession, before: Date())
    }

    // MARK: Totals

    func refresh() {
        guard let store else { return }
        let cal = Calendar.current
        let now = Date()
        todayTotals = store.totals(since: cal.startOfDay(for: now))
        let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? cal.startOfDay(for: now)
        weekTotals = store.totals(since: weekStart)
    }

    /// Call after any manual change to stored data (rename, merge, edit a session).
    func dataChanged() {
        closeSession()      // the open session may have been edited or deleted
        refresh()
        dataVersion += 1
    }

    var todaySeconds: TimeInterval { todayTotals.reduce(0) { $0 + $1.seconds } }
    var weekSeconds: TimeInterval { weekTotals.reduce(0) { $0 + $1.seconds } }

    /// Today's time on the project being tracked right now.
    var currentProjectToday: TimeInterval? {
        guard status == .tracking, let open = openSession, let store else { return nil }
        let key = store.effectiveKey(for: open.key)
        return todayTotals.first(where: { $0.key == key })?.seconds
    }

    var currentProjectName: String? {
        guard let open = openSession else { return current?.project?.name }
        let key = store?.effectiveKey(for: open.key) ?? open.key
        return todayTotals.first(where: { $0.key == key })?.name ?? current?.project?.name
    }

    var menuBarText: String? {
        switch menuBarDisplay {
        case .iconOnly: return nil
        case .todayTotal: return todaySeconds >= 60 ? formatDuration(todaySeconds) : nil
        case .currentProject:
            if let secs = currentProjectToday { return formatDuration(secs) }
            return todaySeconds >= 60 ? formatDuration(todaySeconds) : nil
        }
    }

    // MARK: Actions

    func exportCSV() {
        guard let store else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let url = downloads.appendingPathComponent("Editally-\(f.string(from: Date())).csv")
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
