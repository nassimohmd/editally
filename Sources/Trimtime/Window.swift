import AppKit
import SwiftUI

// The Trimtime window: one toolbar (back + title, the period switcher, page actions and the
// gear) over one page at a time. On macOS 26 the toolbar's controls render in Liquid Glass.

enum Page: Hashable {
    case dashboard, projects, sessions, settings

    var title: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .projects: return "Projects"
        case .sessions: return "Sessions"
        case .settings: return "Settings"
        }
    }
}

final class Navigation: ObservableObject {
    @Published var page: Page = .dashboard
    @Published var period: DashboardPeriod = .today
}

struct MainWindow: View {
    @EnvironmentObject var tracker: Tracker
    @StateObject private var nav = Navigation()
    @StateObject private var projects = ProjectsModel()
    @StateObject private var sessions = SessionsModel()

    var body: some View {
        page
            .frame(minWidth: 960, minHeight: 600)
            .navigationTitle(nav.page.title)
            .modifier(HideDashboardTitle(hidden: nav.page == .dashboard))
            .toolbar { toolbar }
            .modifier(WindowBackground())
            .environmentObject(nav)
            .environmentObject(projects)
            .environmentObject(sessions)
            .onReceive(NotificationCenter.default.publisher(for: .showTrimtimeWindow)) { _ in nav.page = .dashboard }
    }

    @ViewBuilder
    private var page: some View {
        switch nav.page {
        case .dashboard: DashboardView()
        case .projects: ProjectsView()
        case .sessions: SessionsView()
        case .settings: SettingsView()
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if nav.page != .dashboard {
            ToolbarItem(placement: .navigation) {
                Button { nav.page = .dashboard } label: { Image(systemName: "chevron.left") }
                    .help("Back to Dashboard")
                    .keyboardShortcut("[", modifiers: .command)
            }
        }

        if nav.page != .settings {
            ToolbarItem(placement: .principal) {
                Picker("Period", selection: $nav.period) {
                    ForEach(DashboardPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }

        switch nav.page {
        case .dashboard:
            ToolbarItem(placement: .primaryAction) {
                Button { tracker.exportCSV() } label: { Image(systemName: "square.and.arrow.up") }
                    .help("Export all sessions as CSV to Downloads")
            }
        case .projects:
            // One grouped control with fixed icons, so the toolbar never re-lays itself out
            // (and flickers) when the selection changes.
            ToolbarItem(placement: .primaryAction) {
                ControlGroup {
                    Button { projects.merging = true } label: { Label("Merge", systemImage: "arrow.triangle.merge") }
                        .disabled(projects.selection.count < 2)
                        .help("Merge the selected projects (versions like V1, V2, V3) into one")
                    Button { projects.toggleArchive(tracker) } label: { Label("Archive", systemImage: "archivebox") }
                        .disabled(projects.selection.isEmpty)
                        .help(projects.archiveTitle == "Unarchive" ? "Unarchive the selected projects" : "Archive the selected projects")
                    Menu {
                        Button("Rename…") { projects.renaming = projects.selected.first }
                            .disabled(projects.selection.count != 1)
                        Button("Merge…") { projects.merging = true }
                            .disabled(projects.selection.count < 2)
                        Button(projects.archiveTitle) { projects.toggleArchive(tracker) }
                            .disabled(projects.selection.isEmpty)
                        Divider()
                        Button("Split merged") { projects.split(tracker) }
                            .disabled(!projects.canSplit)
                    } label: { Label("More", systemImage: "ellipsis") }
                        .menuIndicator(.hidden)
                        .help("More actions")
                }
                .controlGroupStyle(.navigation)
                .labelStyle(.iconOnly)
            }
        case .sessions:
            ToolbarItem(placement: .primaryAction) {
                Button { sessions.add(tracker) } label: { Label("Add session", systemImage: "plus") }
                    .labelStyle(.titleAndIcon)
                    .help("Add time you forgot to track")
            }
        case .settings:
            ToolbarItem(placement: .primaryAction) { EmptyView() }
        }

        if nav.page != .settings {
            ToolbarItem(placement: .primaryAction) {
                Button { nav.page = .settings } label: { Image(systemName: "gearshape") }
                    .help("Settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

/// The Dashboard needs no title: its period switcher says what you are looking at.
private struct HideDashboardTitle: ViewModifier {
    var hidden: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *), hidden {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// A frosted window, as in the mockups, where the system supports it (macOS 15+).
private struct WindowBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.containerBackground(.thickMaterial, for: .window)
        } else {
            content
        }
    }
}

/// A card title with an optional "All ›" link.
struct CardHeader: View {
    var title: String
    var all: (() -> Void)?

    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .semibold))
            Spacer()
            if let all { AllLink(action: all) }
        }
    }
}
