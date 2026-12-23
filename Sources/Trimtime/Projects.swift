import AppKit
import SwiftUI

// MARK: - Model (shared with the toolbar's Merge, Archive and More buttons)

struct ProjectRow: Identifiable, Hashable {
    var info: ProjectInfo
    var seconds: TimeInterval     // in the chosen period
    var sessions: Int
    var lastWorked: Date?
    var id: String { info.key }
}

@MainActor
final class ProjectsModel: ObservableObject {
    @Published var rows: [ProjectRow] = []
    @Published var selection = Set<String>()
    @Published var showArchived = false
    @Published var search = ""
    @Published var renaming: ProjectInfo?
    @Published var merging = false

    var selected: [ProjectInfo] { rows.filter { selection.contains($0.id) }.map(\.info) }
    var canSplit: Bool { selected.count == 1 && (selected.first?.mergedCount ?? 0) > 0 }
    var archiveTitle: String { !selected.isEmpty && selected.allSatisfy(\.archived) ? "Unarchive" : "Archive" }

    var visible: [ProjectRow] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return rows.filter { row in
            (showArchived || !row.info.archived)
                && (query.isEmpty || row.info.name.localizedCaseInsensitiveContains(query))
        }
    }

    func reload(_ tracker: Tracker, period: DashboardPeriod) {
        guard let store = tracker.store else { rows = []; return }
        let range = period.interval(containing: Date(), store: store)
        var seconds: [String: TimeInterval] = [:], counts: [String: Int] = [:], last: [String: Date] = [:]
        for s in store.sessions(from: range.start, to: range.end) {
            let secs = min(s.end, range.end).timeIntervalSince(max(s.start, range.start))
            guard secs > 0 else { continue }
            seconds[s.projectKey, default: 0] += secs
            counts[s.projectKey, default: 0] += 1
            last[s.projectKey] = max(last[s.projectKey] ?? .distantPast, s.end)
        }
        rows = store.projects()
            .compactMap { p in
                guard let secs = seconds[p.key] else { return nil }
                return ProjectRow(info: p, seconds: secs, sessions: counts[p.key] ?? 0, lastWorked: last[p.key] ?? p.lastSeen)
            }
            .sorted { $0.seconds > $1.seconds }
        selection = selection.intersection(rows.map(\.id))
    }

    func toggleArchive(_ tracker: Tracker) {
        let archive = !selected.allSatisfy(\.archived)
        tracker.store?.setArchived(selected.map(\.key), archive)
        tracker.dataChanged()
    }

    func split(_ tracker: Tracker) {
        guard let p = selected.first else { return }
        tracker.store?.split(p.key)
        tracker.dataChanged()
    }
}

// MARK: - Page

struct ProjectsView: View {
    @EnvironmentObject var tracker: Tracker
    @EnvironmentObject var nav: Navigation
    @EnvironmentObject var model: ProjectsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                header.padding(.horizontal, 20).padding(.vertical, 16)
                Divider().opacity(0.6)
                table
            }
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            Label("Double-click a project to rename it. Renames, merges and archiving never delete time, and can all be undone.",
                  systemImage: "info.circle")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 28).padding(.top, 10).padding(.bottom, 22)
        .onAppear(perform: reload)
        .onChange(of: nav.period) { _ in reload() }
        .onChange(of: tracker.dataVersion) { _ in reload() }
        .sheet(item: $model.renaming) { (p: ProjectInfo) in
            RenameSheet(project: p) { newName in
                tracker.store?.rename(key: p.key, to: newName)
                tracker.dataChanged()
            }
        }
        .sheet(isPresented: $model.merging) {
            MergeSheet(projects: model.selected) { target in
                tracker.store?.merge(model.selected.map(\.key), into: target)
                model.selection = [target]
                tracker.dataChanged()
            }
        }
    }

    private func reload() { model.reload(tracker, period: nav.period) }

    private var header: some View {
        let visible = model.visible
        let total = visible.reduce(0) { $0 + $1.seconds }
        var detail = "\(formatDuration(total)) in total"
        if !model.selection.isEmpty { detail = "\(model.selection.count) selected · " + detail }
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(visible.count) project\(visible.count == 1 ? "" : "s") \(nav.period.phrase)")
                    .font(.system(size: 17, weight: .semibold))
                Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Show archived", isOn: $model.showArchived).toggleStyle(.checkbox)
            SearchField(text: $model.search, prompt: "Search projects").frame(width: 220)
        }
    }

    private var table: some View {
        Table(model.visible, selection: $model.selection) {
            TableColumn("Project") { row in
                HStack(spacing: 10) {
                    Dot(color: tracker.color(forProject: row.id), size: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(row.info.name).font(.system(size: 13, weight: .medium))
                            if row.info.mergedCount > 0 {
                                Image(systemName: "arrow.triangle.merge").font(.system(size: 10)).foregroundStyle(.secondary)
                                    .help("\(row.info.mergedCount) merged in")
                            }
                            if row.info.archived {
                                Text("Archived").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            }
                        }
                        Text(locationText(row.info)).font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.vertical, 4)
            }
            TableColumn("App") { row in
                HStack(spacing: 7) {
                    AppLogo(editor: row.info.editor, size: 16)
                    Text(Editor(rawValue: row.info.editor)?.rawValue ?? row.info.editor).lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 150)
            TableColumn(nav.period.label) { row in Text(formatDuration(row.seconds)).monospacedDigit() }.width(90)
            TableColumn("Sessions") { row in Text("\(row.sessions)").monospacedDigit() }.width(70)
            TableColumn("Last worked") { row in Text(lastWorked(row.lastWorked)) }.width(110)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self) { keys in
            Button("Rename…") { model.renaming = model.rows.first { keys.first == $0.id }?.info }
                .disabled(keys.count != 1)
            Button("Merge…") { model.selection = keys; model.merging = true }.disabled(keys.count < 2)
            Button(model.archiveTitle) { model.selection = keys; model.toggleArchive(tracker) }
        } primaryAction: { keys in
            if keys.count == 1 { model.renaming = model.rows.first { keys.first == $0.id }?.info }
        }
        .overlay {
            if model.visible.isEmpty {
                Text(model.search.isEmpty ? "Nothing tracked \(nav.period.phrase)" : "No matching projects")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func lastWorked(_ date: Date?) -> String {
        guard let date else { return "–" }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    private func locationText(_ p: ProjectInfo) -> String {
        if p.key.hasPrefix("resolve:") {
            return locationHint(forKey: p.key).map { "Resolve library › \($0)" } ?? "DaVinci Resolve project"
        }
        if p.key.hasPrefix("/") { return (p.key as NSString).abbreviatingWithTildeInPath }
        if p.key.hasPrefix("app:") { return "Time in app" }
        return "Detected by name only"
    }
}

/// A native search field (NSSearchField) for macOS 13, where `.searchable` belongs to the toolbar.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.controlSize = .regular
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }
}

// MARK: - Sheets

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
