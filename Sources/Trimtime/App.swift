import AppKit
import SwiftUI

extension Notification.Name {
    static let showTrimtimeWindow = Notification.Name("showTrimtimeWindow")
}

/// Opening Trimtime from Finder, Spotlight or the Dock shows its window, so a launch always does
/// something visible even when the menu-bar icon is hidden (e.g. behind the notch on a full menu bar).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = Updater.shared
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NotificationCenter.default.post(name: .showTrimtimeWindow, object: nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: .showTrimtimeWindow, object: nil)
        return false
    }
}

/// The menu-bar label is always alive, so it carries the `openWindow` action for the app delegate.
struct MenuBarLabel: View {
    @EnvironmentObject var tracker: Tracker
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: MenuBarIcon.image)
            if let text = tracker.menuBarText { Text(text) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showTrimtimeWindow)) { _ in
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "manage")
        }
    }
}

#if !TESTS
@main
#endif
struct TrimtimeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var tracker = Tracker()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(tracker)
        } label: {
            MenuBarLabel().environmentObject(tracker)
        }
        .menuBarExtraStyle(.window)

        Window("Trimtime", id: "manage") {
            MainWindow().environmentObject(tracker)
        }
        .defaultSize(width: 1120, height: 640)
        .windowToolbarStyle(.unified)
    }
}

// MARK: - Menu bar popover

struct MenuView: View {
    @EnvironmentObject var tracker: Tracker
    private var adding = State(initialValue: false)
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusCard
            totalsSection(title: "Today", total: tracker.todaySeconds, rows: tracker.todayTotals, limit: 8)
            divider
            totalsSection(title: "This week", total: tracker.weekSeconds, rows: tracker.weekTotals, limit: 5)
            divider

            HStack {
                Text("Pause tracking")
                Spacer()
                Toggle("Pause tracking", isOn: $tracker.isPaused).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 4)

            addTime

            HStack(spacing: 8) {
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "manage")
                } label: {
                    Text("Dashboard").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(fill: 0.12))
                .keyboardShortcut("d", modifiers: .command)

                Button { NSApp.terminate(nil) } label: {
                    Text("Quit").font(.system(size: 13)).padding(.horizontal, 8)
                }
                .buttonStyle(PillButtonStyle(fill: 0.08))
                .keyboardShortcut("q", modifiers: .command)
            }

            if let error = tracker.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    // MARK: Adding time by hand

    @ViewBuilder private var addTime: some View {
        let projects = (tracker.store?.projects() ?? []).filter { !$0.archived && !TeamSync.isPlaceholder($0.key) }
        if adding.wrappedValue {
            AddTimeForm(projects: projects) { adding.wrappedValue = false }
                .padding(.horizontal, 4)
        } else {
            Button { adding.wrappedValue = true } label: {
                Text("Add minutes to a project…").font(.system(size: 13)).frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(fill: 0.08))
            .disabled(projects.isEmpty)
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.5)
    }

    // MARK: Status

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Dot(color: statusColor)
                Text(statusTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if tracker.status == .tracking, tracker.switchingTo == nil, let app = tracker.iconEditor {
                    AppLogo(editor: app.rawValue, size: 11).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                }
                Text(statusDetail).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.leading, 16).padding(.top, 3)

            if let diagnostic = tracker.diagnostic {
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.vertical, 12)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 13)).foregroundStyle(.yellow)
                    Text(diagnostic.message)
                        .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if diagnostic.fixesWithAccessibility {
                        Button { tracker.openAccessibilitySettings() } label: {
                            Text("Fix").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 5)
                        }
                        .buttonStyle(PillButtonStyle(fill: 0.12, vertical: 4))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private var statusColor: Color {
        switch tracker.status {
        case .tracking: return .green
        case .idle, .noProject: return .yellow
        case .paused, .locked, .waiting: return Color.secondary.opacity(0.7)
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

    // MARK: Totals

    @ViewBuilder
    private func totalsSection(title: String, total: TimeInterval, rows: [ProjectTotal], limit: Int) -> some View {
        let visible = rows.filter { !$0.archived }
        let names = disambiguatedNames(visible.map { (key: $0.key, name: $0.name) })
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer()
                Text(formatDuration(total)).monospacedDigit()
            }
            .font(.system(size: 13, weight: .semibold))

            if visible.isEmpty {
                Text("Nothing tracked yet").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(visible.prefix(limit)) { row in
                    HStack(spacing: 9) {
                        Dot(color: tracker.color(forProject: row.key))
                        Text(names[row.key] ?? row.name).lineLimit(1).truncationMode(.middle)
                        AppLogo(editor: row.editor, size: 14).foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        Text(formatDuration(row.seconds)).monospacedDigit()
                    }
                    .font(.system(size: 13))
                }
            }
        }
        .padding(.horizontal, 4)
    }
}

/// The popover's quiet, neutral capsule buttons.
struct PillButtonStyle: ButtonStyle {
    var fill: Double
    var vertical: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.vertical, vertical)
            .padding(.horizontal, 8)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? fill + 0.08 : fill)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            .contentShape(Capsule())
    }
}
