import SwiftUI

/// Adds time to a project from the menu-bar popover: calls, messages, work away from the Mac.
struct AddTimeForm: View {
    struct UI { var project: String, minutes = 15, day = Date(), note = "" }

    @EnvironmentObject var tracker: Tracker
    let projects: [ProjectInfo]
    let done: () -> Void
    private var ui: State<UI>

    init(projects: [ProjectInfo], done: @escaping () -> Void) {
        self.projects = projects
        self.done = done
        ui = State(initialValue: UI(project: projects.first?.key ?? ""))
    }

    var body: some View {
        let names = disambiguatedNames(projects.map { (key: $0.key, name: $0.name) })
        VStack(alignment: .leading, spacing: 10) {
            Picker("Project", selection: ui.projectedValue.project) {
                ForEach(projects) { Text(names[$0.key] ?? $0.name).tag($0.key) }
            }
            Picker("Minutes", selection: ui.projectedValue.minutes) {
                ForEach([5, 10, 15, 30, 45, 60], id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            Stepper("\(ui.wrappedValue.minutes) min", value: ui.projectedValue.minutes, in: 1...Store.mostAddedMinutes)
            DatePicker("Day", selection: ui.projectedValue.day, in: ...Date(), displayedComponents: .date)
            TextField("Note (optional, stays on this Mac)", text: ui.projectedValue.note).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Add \(ui.wrappedValue.minutes) min", action: add).keyboardShortcut(.defaultAction)
                    .disabled(ui.wrappedValue.project.isEmpty)
            }
        }
        .font(.system(size: 13))
    }

    private func add() {
        let s = ui.wrappedValue
        guard let project = projects.first(where: { $0.key == s.project }) else { return }
        tracker.store?.addTime(minutes: s.minutes, to: project, on: s.day, note: s.note)
        tracker.dataChanged()
        done()
    }
}
