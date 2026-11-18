import AppKit
import SwiftUI

@main
struct EditallyApp: App {
    @StateObject private var tracker = Tracker()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(tracker)
        } label: {
            HStack(spacing: 4) {
                if let editor = tracker.iconEditor {
                    Image(nsImage: MenuBarIcon.image(for: editor, active: tracker.status == .tracking))
                } else {
                    Image(systemName: "film")
                }
                if let text = tracker.menuBarText { Text(text) }
            }
        }
        .menuBarExtraStyle(.window)

        Window("Editally", id: "manage") {
            ManageView().environmentObject(tracker)
        }
        .defaultSize(width: 820, height: 620)
    }
}

// MARK: - Menu bar popover

struct MenuView: View {
    @EnvironmentObject var tracker: Tracker
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusRow

            if let diagnostic = tracker.diagnostic {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.circle")
                    Text(diagnostic.message).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if diagnostic.fixesWithAccessibility {
                        Button("Fix") { tracker.openAccessibilitySettings() }.buttonStyle(.link)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Divider()
            totalsSection(title: "Today", total: tracker.todaySeconds, rows: tracker.todayTotals, limit: 8, showGoal: true)
            Divider()
            totalsSection(title: "This week", total: tracker.weekSeconds, rows: tracker.weekTotals, limit: 5, showGoal: false)
            Divider()

            Toggle("Pause tracking", isOn: $tracker.isPaused).toggleStyle(.switch).controlSize(.small)

            HStack {
                Button("Dashboard…") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "manage")
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)

            if let error = tracker.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var statusRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle).font(.headline).lineLimit(1)
                Text(statusDetail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var statusColor: Color {
        switch tracker.status {
        case .tracking: return .green
        case .idle, .noProject: return .yellow
        case .paused, .locked: return .gray
        case .waiting: return .secondary
        }
    }

    private var statusTitle: String {
        switch tracker.status {
        case .tracking: return tracker.currentProjectName ?? "Tracking"
        case .noProject: return "No project open"
        case .idle: return "Idle"
        case .locked: return "Screen locked"
        case .paused: return "Paused"
        case .waiting: return "Waiting for an editor"
        }
    }

    private var statusDetail: String {
        let editor = tracker.current?.editor.shortName ?? "editor"
        switch tracker.status {
        case .tracking:
            let tracked = tracker.iconEditor?.shortName ?? editor
            if let next = tracker.switchingTo {
                return "Still counting \(tracked); \(next) counts after \(formatHold(tracker.minimumSessionLength))"
            }
            return "Tracking in \(tracked)"
        case .noProject: return "\(editor) is open; nothing is recorded until a project is"
        case .idle: return "No input for \(Int(tracker.idleThreshold / 60)) min, not counting"
        case .locked: return "Not counting while the Mac is locked"
        case .paused: return "Nothing is being recorded"
        case .waiting: return "Open a supported editor"
        }
    }

    @ViewBuilder
    private func totalsSection(title: String, total: TimeInterval, rows: [ProjectTotal], limit: Int, showGoal: Bool) -> some View {
        let visible = rows.filter { !$0.archived }
        let names = disambiguatedNames(visible.map { (key: $0.key, name: $0.name) })
        let goal = tracker.dailyGoalHours * 3600
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                if showGoal && goal > 0 {
                    Text("\(formatDuration(total)) of \(formatDuration(goal))").font(.subheadline.monospacedDigit())
                } else {
                    Text(formatDuration(total)).font(.subheadline.monospacedDigit())
                }
            }
            if showGoal && goal > 0 {
                ProgressView(value: min(total / goal, 1)).tint(total >= goal ? .green : .accentColor)
            }
            if visible.isEmpty {
                Text("Nothing tracked yet").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(visible.prefix(limit)) { row in
                    HStack {
                        Text(names[row.key] ?? row.name).lineLimit(1)
                        Text(Editor.shortName(for: row.editor)).font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Text(formatDuration(row.seconds)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }
}

// MARK: - Management window

struct ManageView: View {
    var body: some View {
        TabView {
            DashboardView().tabItem { Text("Dashboard") }
            ProjectsView().tabItem { Text("Projects") }
            SessionsView().tabItem { Text("Sessions") }
            SettingsView().tabItem { Text("Settings") }
        }
        .padding(12)
        .frame(minWidth: 680, minHeight: 440)
    }
}

// MARK: Projects tab
//
// Note: these views hold SwiftUI `State` values directly instead of using the `@State` attribute.
// In current SwiftUI `@State` is a macro whose plugin only ships with full Xcode; this way the app
// builds with just the Command Line Tools.

struct ProjectsUI {
    var projects: [ProjectInfo] = []
    var selection = Set<String>()
    var showArchived = false
    var renaming: ProjectInfo?
    var merging = false
}

struct ProjectsView: View {
    @EnvironmentObject var tracker: Tracker
    private var ui = State(initialValue: ProjectsUI())

    private var s: ProjectsUI { ui.wrappedValue }
    private var visible: [ProjectInfo] { s.projects.filter { s.showArchived || !$0.archived } }
    private var selected: [ProjectInfo] { s.projects.filter { s.selection.contains($0.key) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Table(visible, selection: ui.projectedValue.selection) {
                TableColumn("Project") { p in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(p.name).fontWeight(.medium)
                            if p.mergedCount > 0 { tag("+\(p.mergedCount) merged") }
                            if p.archived { tag("archived") }
                        }
                        Text(locationText(p)).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                TableColumn("Editor") { p in Text(Editor.shortName(for: p.editor)) }.width(90)
                TableColumn("Total") { p in Text(formatDuration(p.seconds)).monospacedDigit() }.width(80)
                TableColumn("Last used") { p in
                    Text(p.lastSeen, format: .dateTime.day().month(.abbreviated).hour().minute())
                }.width(130)
            }

            HStack {
                Toggle("Show archived", isOn: ui.projectedValue.showArchived)
                Spacer()
                Button("Rename…") { ui.wrappedValue.renaming = selected.first }.disabled(selected.count != 1)
                Button("Merge…") { ui.wrappedValue.merging = true }.disabled(selected.count < 2)
                    .help("Combine versions like V1, V2, V3 into one project")
                Button("Split merged") {
                    if let p = selected.first { tracker.store?.split(p.key); changed() }
                }
                .disabled(!(selected.count == 1 && (selected.first?.mergedCount ?? 0) > 0))
                Button(selected.allSatisfy(\.archived) && !selected.isEmpty ? "Unarchive" : "Archive") {
                    let archive = !selected.allSatisfy(\.archived)
                    tracker.store?.setArchived(selected.map(\.key), archive)
                    changed()
                }
                .disabled(selected.isEmpty)
            }
            Text("Renames, merges and archiving never delete time; they can all be undone.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear(perform: reload)
        .onChange(of: tracker.dataVersion) { _ in reload() }
        .sheet(item: ui.projectedValue.renaming) { (p: ProjectInfo) in
            RenameSheet(project: p) { newName in
                tracker.store?.rename(key: p.key, to: newName); changed()
            }
        }
        .sheet(isPresented: ui.projectedValue.merging) {
            MergeSheet(projects: selected) { target in
                tracker.store?.merge(selected.map(\.key), into: target)
                ui.wrappedValue.selection = [target]
                changed()
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
    }

    private func locationText(_ p: ProjectInfo) -> String {
        if p.key.hasPrefix("resolve:") {
            let hint = locationHint(forKey: p.key)
            return hint.map { "Resolve project library › \($0)" } ?? "Resolve project library"
        }
        if p.key.hasPrefix("/") { return (p.key as NSString).abbreviatingWithTildeInPath }
        if p.key.hasPrefix("app:") { return "Time in the app" }
        return "Detected by name only"
    }

    private func reload() { ui.wrappedValue.projects = tracker.store?.projects() ?? [] }
    private func changed() { tracker.dataChanged(); reload() }
}

struct RenameSheet: View {
    let project: ProjectInfo
    let onSave: (String?) -> Void
    private var text: State<String>
    @Environment(\.dismiss) private var dismiss

    init(project: ProjectInfo, onSave: @escaping (String?) -> Void) {
        self.project = project
        self.onSave = onSave
        self.text = State(initialValue: project.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename project").font(.headline)
            TextField("Name", text: text.projectedValue).frame(width: 320)
            Text("Detected as “\(project.detectedName)”").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Use detected name") { onSave(nil); dismiss() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(text.wrappedValue); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }
}

struct MergeSheet: View {
    let projects: [ProjectInfo]
    let onMerge: (String) -> Void
    private var target: State<String>
    @Environment(\.dismiss) private var dismiss

    init(projects: [ProjectInfo], onMerge: @escaping (String) -> Void) {
        self.projects = projects
        self.onMerge = onMerge
        self.target = State(initialValue: projects.first?.key ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Merge \(projects.count) projects").font(.headline)
            Text("Their time is combined under one name. Use “Split merged” to undo.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Keep the name of", selection: target.projectedValue) {
                ForEach(projects) { p in Text(p.name).tag(p.key) }
            }
            .frame(width: 360)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Merge") { onMerge(target.wrappedValue); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }
}

// MARK: Sessions tab

struct SessionDraft: Identifiable {
    let id = UUID()
    var sessionID: Int64?
    var projectKey: String
    var start: Date
    var end: Date
}

struct SessionsUI {
    var day = Calendar.current.startOfDay(for: Date())
    var rows: [SessionRow] = []
    var selection: Int64?
    var editing: SessionDraft?
    var confirmDelete = false
}

struct SessionsView: View {
    @EnvironmentObject var tracker: Tracker
    private var ui = State(initialValue: SessionsUI())

    private var s: SessionsUI { ui.wrappedValue }
    private var selectedRow: SessionRow? { s.rows.first { $0.id == s.selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                DatePicker("", selection: ui.projectedValue.day, displayedComponents: .date)
                    .labelsHidden().frame(width: 130)
                Button { shift(1) } label: { Image(systemName: "chevron.right") }
                Button("Today") { ui.wrappedValue.day = Calendar.current.startOfDay(for: Date()) }
                Spacer()
                Text("Total \(formatDuration(s.rows.reduce(0) { $0 + $1.duration }))").monospacedDigit()
            }

            Table(s.rows, selection: ui.projectedValue.selection) {
                TableColumn("Project") { r in Text(r.projectName) }
                TableColumn("Editor") { r in Text(Editor.shortName(for: r.editor)) }.width(90)
                TableColumn("Start") { r in Text(r.start, format: .dateTime.hour().minute()) }.width(70)
                TableColumn("End") { r in Text(r.end, format: .dateTime.hour().minute()) }.width(70)
                TableColumn("Duration") { r in Text(formatDuration(r.duration)).monospacedDigit() }.width(80)
            }

            HStack {
                Button("Add session…") {
                    let start = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: s.day) ?? s.day
                    ui.wrappedValue.editing = SessionDraft(sessionID: nil,
                                                          projectKey: tracker.store?.projects().first?.key ?? "",
                                                          start: start, end: start.addingTimeInterval(3600))
                }
                Button("Edit…") {
                    if let r = selectedRow {
                        ui.wrappedValue.editing = SessionDraft(sessionID: r.id, projectKey: r.projectKey,
                                                              start: r.start, end: r.end)
                    }
                }
                .disabled(selectedRow == nil)
                Button("Delete…", role: .destructive) { ui.wrappedValue.confirmDelete = true }
                    .disabled(selectedRow == nil)
                Spacer()
            }
        }
        .onAppear(perform: reload)
        .onChange(of: s.day) { _ in reload() }
        .onChange(of: tracker.dataVersion) { _ in reload() }
        .sheet(item: ui.projectedValue.editing) { (draft: SessionDraft) in
            SessionEditor(draft: draft, projects: tracker.store?.projects() ?? []) { result in
                guard let store = tracker.store,
                      let project = store.projects().first(where: { $0.key == result.projectKey }) else { return }
                if let id = result.sessionID {
                    store.updateSession(id: id, project: project, start: result.start, end: result.end)
                } else {
                    store.addSession(project: project, start: result.start, end: result.end)
                }
                tracker.dataChanged()
            }
        }
        .confirmationDialog("Delete this session?", isPresented: ui.projectedValue.confirmDelete) {
            Button("Delete", role: .destructive) {
                if let r = selectedRow {
                    tracker.store?.deleteSession(id: r.id)
                    ui.wrappedValue.selection = nil
                    tracker.dataChanged()
                }
            }
        } message: {
            if let r = selectedRow { Text("\(r.projectName), \(formatDuration(r.duration)). This can't be undone.") }
        }
    }

    private func shift(_ days: Int) {
        ui.wrappedValue.day = Calendar.current.date(byAdding: .day, value: days, to: s.day) ?? s.day
    }

    private func reload() {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: s.day) ?? s.day
        ui.wrappedValue.rows = tracker.store?.sessions(from: s.day, to: end) ?? []
    }
}

struct SessionEditor: View {
    let projects: [ProjectInfo]
    let onSave: (SessionDraft) -> Void
    private var draftState: State<SessionDraft>
    @Environment(\.dismiss) private var dismiss

    init(draft: SessionDraft, projects: [ProjectInfo], onSave: @escaping (SessionDraft) -> Void) {
        self.projects = projects
        self.onSave = onSave
        self.draftState = State(initialValue: draft)
    }

    private var draft: SessionDraft { draftState.wrappedValue }
    private var binding: Binding<SessionDraft> { draftState.projectedValue }

    private var sortedProjects: [ProjectInfo] {
        projects.filter { !$0.archived || $0.key == draft.projectKey }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private var valid: Bool { draft.end > draft.start && !draft.projectKey.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.sessionID == nil ? "Add session" : "Edit session").font(.headline)
            Form {
                Picker("Project", selection: binding.projectKey) {
                    ForEach(sortedProjects) { p in
                        Text("\(p.name) · \(Editor.shortName(for: p.editor))").tag(p.key)
                    }
                }
                DatePicker("Start", selection: binding.start, displayedComponents: [.date, .hourAndMinute])
                DatePicker("End", selection: binding.end, displayedComponents: [.date, .hourAndMinute])
                LabeledContent("Duration",
                               value: valid ? formatDuration(draft.end.timeIntervalSince(draft.start)) : "End must be after start")
            }
            .frame(width: 400)
            if projects.isEmpty {
                Text("Projects appear here once they've been tracked at least once.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(draft); dismiss() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20)
    }
}

// MARK: Settings tab

struct SettingsView: View {
    @EnvironmentObject var tracker: Tracker

    var body: some View {
        Form {
            Section("Tracking") {
                Picker("Stop counting after no input for", selection: Binding(
                    get: { Int(tracker.idleThreshold / 60) },
                    set: { tracker.idleThreshold = TimeInterval($0 * 60) })) {
                    ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Minimum session length", selection: Binding(
                    get: { tracker.minimumSessionLength }, set: { tracker.minimumSessionLength = $0 })) {
                    ForEach([0.0, 30, 60, 120, 180, 300, 600], id: \.self) { Text(formatHold($0)).tag($0) }
                }
                Text("When you switch to another app or project, it has to stay in front this long before a new session starts. Shorter visits stay in the current session.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Launch at login", isOn: Binding(
                    get: { tracker.launchAtLogin }, set: { tracker.launchAtLogin = $0 }))
            }
            Section {
                ForEach(Editor.allCases) { editor in
                    Toggle(isOn: Binding(get: { tracker.isEnabled(editor) },
                                         set: { tracker.setEnabled(editor, $0) })) {
                        HStack {
                            Text(editor.rawValue)
                            if !editor.isInstalled {
                                Text("not installed").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            } header: {
                Text("Apps")
            } footer: {
                Text("Photoshop and Lightroom are tracked as time in the app, not per file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Menu bar") {
                Picker("Today's total", selection: Binding(
                    get: { tracker.menuBarDisplay }, set: { tracker.menuBarDisplay = $0 })) {
                    ForEach(MenuBarDisplay.allCases) { Text($0.label).tag($0) }
                }
                Picker("Daily goal", selection: Binding(
                    get: { tracker.dailyGoalHours }, set: { tracker.dailyGoalHours = $0 })) {
                    Text("Off").tag(0.0)
                    ForEach([2.0, 3, 4, 5, 6, 7, 8, 10], id: \.self) { Text("\(Int($0)) hours").tag($0) }
                }
            }
            Section("Permissions") {
                LabeledContent("Accessibility", value: tracker.accessibilityTrusted ? "Allowed" : "Not allowed")
                if !tracker.accessibilityTrusted {
                    Button("Open Accessibility settings") { tracker.openAccessibilitySettings() }
                }
            }
            Section("Data") {
                Text("Everything is stored in one file on this Mac. Nothing is sent anywhere.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Export all sessions as CSV") { tracker.exportCSV() }
                    Button("Show data file") { tracker.revealData() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// "Off", "30 sec", "3 min".
func formatHold(_ seconds: TimeInterval) -> String {
    if seconds <= 0 { return "Off" }
    if seconds < 60 { return "\(Int(seconds)) sec" }
    return "\(Int(seconds / 60)) min"
}
