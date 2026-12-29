import AppKit
import SwiftUI

// MARK: - Model (shared with the toolbar's Add session button)

struct SessionDraft: Identifiable {
    let id = UUID()
    var sessionID: Int64?
    var projectKey: String
    var start: Date
    var end: Date
}

@MainActor
final class SessionsModel: ObservableObject {
    /// Any date inside the period being shown.
    @Published var anchor = Date()
    @Published var rows: [SessionRow] = []
    @Published var selection: Int64?
    @Published var editing: SessionDraft?
    @Published var deleting: SessionRow?

    func reload(_ tracker: Tracker, period: DashboardPeriod) {
        let range = period.interval(containing: anchor, store: tracker.store)
        rows = tracker.store?.sessions(from: range.start, to: range.end) ?? []
        if let id = selection, !rows.contains(where: { $0.id == id }) { selection = nil }
    }

    func add(_ tracker: Tracker) {
        let day = Calendar.current.isDateInToday(anchor) || anchor > Date() ? Date() : anchor
        let start = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: day) ?? day
        editing = SessionDraft(sessionID: nil, projectKey: tracker.store?.projects().first?.key ?? "",
                               start: start, end: start.addingTimeInterval(3600))
    }

    func edit(_ row: SessionRow) {
        editing = SessionDraft(sessionID: row.id, projectKey: row.projectKey, start: row.start, end: row.end)
    }
}

// MARK: - Page

struct SessionsView: View {
    @EnvironmentObject var tracker: Tracker
    @EnvironmentObject var nav: Navigation
    @EnvironmentObject var model: SessionsModel

    private var period: DashboardPeriod { nav.period }
    private var range: DateInterval { period.interval(containing: model.anchor, store: tracker.store) }
    private var isCurrent: Bool { range.contains(Date()) || period == .allTime }
    private var total: TimeInterval { model.rows.reduce(0) { $0 + clipped($1) } }

    var body: some View {
        VStack(spacing: 18) {
            header
            VStack(spacing: 0) { table }
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.primary.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(.horizontal, 28).padding(.top, 10).padding(.bottom, 28)
        .onAppear(perform: reload)
        .onChange(of: nav.period) { _ in model.anchor = Date(); reload() }
        .onChange(of: model.anchor) { _ in reload() }
        .onChange(of: tracker.dataVersion) { _ in reload() }
        .sheet(item: $model.editing) { (draft: SessionDraft) in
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
        .confirmationDialog("Delete this session?", isPresented: Binding(
            get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }), presenting: model.deleting) { row in
            Button("Delete", role: .destructive) {
                tracker.store?.deleteSession(id: row.id)
                model.selection = nil
                tracker.dataChanged()
            }
        } message: { row in
            Text("\(row.projectName), \(formatDuration(row.duration)). This can't be undone.")
        }
    }

    private func reload() { model.reload(tracker, period: period) }

    private func clipped(_ r: SessionRow) -> TimeInterval {
        max(0, min(r.end, range.end).timeIntervalSince(max(r.start, range.start)))
    }

    // MARK: Header: period stepper, total and the day's timeline

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if period != .allTime {
                    stepButton("chevron.left", help: "Previous") { shift(-1) }
                }
                Text(rangeTitle).font(.system(size: 17, weight: .semibold))
                if period != .allTime {
                    stepButton("chevron.right", help: "Next") { shift(1) }.disabled(isCurrent)
                    if !isCurrent {
                        Button("Today") { model.anchor = Date() }.controlSize(.small)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(formatDuration(total)).font(.system(size: 22, weight: .semibold)).monospacedDigit()
                    Text("\(model.rows.count) session\(model.rows.count == 1 ? "" : "s")")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            if period == .today, !timed.isEmpty { timeline }
        }
        .card()
    }

    private func stepButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .glassCapsule()
        .help(help)
    }

    private func shift(_ n: Int) {
        let unit: Calendar.Component = period == .today ? .day : period == .week ? .weekOfYear : .month
        model.anchor = Calendar.current.date(byAdding: unit, value: n, to: model.anchor) ?? model.anchor
    }

    private var rangeTitle: String {
        let start = range.start
        switch period {
        case .today:
            if Calendar.current.isDateInToday(start) { return "Today, " + start.formatted(.dateTime.day().month(.wide)) }
            return start.formatted(.dateTime.weekday(.wide).day().month(.wide))
        case .week:
            let end = range.end.addingTimeInterval(-1)
            return "\(start.formatted(.dateTime.day().month(.abbreviated))) – \(end.formatted(.dateTime.day().month(.abbreviated).year()))"
        case .month: return start.formatted(.dateTime.month(.wide).year())
        case .allTime: return "Since \(start.formatted(.dateTime.day().month(.abbreviated).year()))"
        }
    }

    /// Sessions with real times; time added by hand has none.
    private var timed: [SessionRow] { model.rows.filter { !$0.isAdded } }

    /// The day's sessions on a strip from the first hour worked to the last.
    private var timeline: some View {
        let cal = Calendar.current
        let firstHour = cal.component(.hour, from: timed.map(\.start).min() ?? range.start)
        let lastEnd = timed.map(\.end).max() ?? range.end
        let lastHour = min(24, cal.component(.hour, from: lastEnd) + 1)
        let from = cal.date(bySettingHour: max(0, firstHour - 1), minute: 0, second: 0, of: range.start) ?? range.start
        let to = cal.date(byAdding: .hour, value: max(lastHour + 1, firstHour + 4), to: range.start) ?? range.end
        let span = to.timeIntervalSince(from)
        let ticks = stride(from: from, to: to.addingTimeInterval(1), by: span > 10 * 3600 ? 2 * 3600 : 3600).map { $0 }
        return VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.06))
                    ForEach(timed) { r in
                        let x = max(0, r.start.timeIntervalSince(from)) / span * geo.size.width
                        let w = max(4, min(r.end, to).timeIntervalSince(max(r.start, from)) / span * geo.size.width)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(tracker.color(forProject: r.projectKey))
                            .opacity(model.selection == nil || model.selection == r.id ? 1 : 0.4)
                            .frame(width: w)
                            .offset(x: x)
                            .help("\(r.projectName) · \(formatDuration(r.duration))")
                            .onTapGesture { model.selection = r.id }
                    }
                }
            }
            .frame(height: 22)
            GeometryReader { geo in
                ForEach(ticks, id: \.self) { t in
                    Text(t.formatted(.dateTime.hour()))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                        .position(x: t.timeIntervalSince(from) / span * geo.size.width, y: 6)
                }
            }
            .frame(height: 12)
        }
    }

    // MARK: Table

    private var showsDate: Bool { period != .today }

    private var table: some View {
        Table(model.rows, selection: $model.selection) {
            TableColumn("Project") { r in
                HStack(spacing: 10) {
                    Dot(color: tracker.color(forProject: r.projectKey), size: 10)
                    Text(r.projectName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if let note = r.note, !note.isEmpty {
                        Text(note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).help(note)
                    }
                }
                .padding(.vertical, 3)
            }
            TableColumn("App") { r in AppLogo(editor: r.editor, size: 16).foregroundStyle(.secondary) }.width(50)
            TableColumn("Start") { r in Text(startText(r)).monospacedDigit() }.width(showsDate ? 150 : 80)
            TableColumn("End") { r in Text(r.isAdded ? "" : r.end.formatted(.dateTime.hour().minute())).monospacedDigit() }.width(80)
            TableColumn("Duration") { r in Text(formatDuration(r.duration)).monospacedDigit() }.width(80)
            TableColumn("") { r in
                if model.selection == r.id {
                    HStack(spacing: 6) {
                        Button("Edit") { model.edit(r) }
                        Button("Delete", role: .destructive) { model.deleting = r }
                    }
                    .controlSize(.small)
                }
            }
            .width(120)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: Int64.self) { ids in
            if let id = ids.first, let r = model.rows.first(where: { $0.id == id }) {
                Button("Edit…") { model.edit(r) }
                Button("Delete…", role: .destructive) { model.deleting = r }
            }
        } primaryAction: { ids in
            if let id = ids.first, let r = model.rows.first(where: { $0.id == id }) { model.edit(r) }
        }
        .overlay {
            if model.rows.isEmpty { Text("No sessions").foregroundStyle(.secondary) }
        }
    }

    private func startText(_ r: SessionRow) -> String {
        guard r.isAdded else { return timeText(r.start) }
        return showsDate ? r.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", added" : "Added"
    }

    private func timeText(_ date: Date) -> String {
        showsDate ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                  : date.formatted(.dateTime.hour().minute())
    }
}

// MARK: - Editor sheet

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
