import AppKit
import SwiftUI

struct SettingsUI {
    var sessionCount = 0
    var since: Date?
    var sheet: TeamSheet?
    var leaving = false
    var teamError: String?
}

enum TeamSheet: String, Identifiable {
    case join, projects, words, name
    var id: String { rawValue }
}

struct SettingsView: View {
    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var team = TeamSync.shared
    @EnvironmentObject var tracker: Tracker
    private var ui = State(initialValue: SettingsUI())

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 0) {
                    section("Tracking") {
                        row("Stop counting after no input for") {
                            Picker("", selection: Binding(
                                get: { Int(tracker.idleThreshold / 60) },
                                set: { tracker.idleThreshold = TimeInterval($0 * 60) })) {
                                ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) min").tag($0) }
                            }
                        }
                        row("Minimum session length", detail: "Shorter visits to another project stay in the current session") {
                            Picker("", selection: Binding(
                                get: { tracker.minimumSessionLength },
                                set: { tracker.minimumSessionLength = $0 })) {
                                ForEach([0.0, 30, 60, 120, 180, 300, 600], id: \.self) { Text(formatHold($0)).tag($0) }
                            }
                        }
                        row("Launch at login", last: true) {
                            Toggle("", isOn: Binding(get: { tracker.launchAtLogin },
                                                     set: { tracker.launchAtLogin = $0 }))
                        }
                    }
                    section("Apps") {
                        ForEach(Editor.allCases) { editor in
                            row(editor.rawValue, detail: appDetail(editor), last: editor == Editor.allCases.last) {
                                Toggle("", isOn: Binding(get: { tracker.isEnabled(editor) },
                                                         set: { tracker.setEnabled(editor, $0) }))
                            }
                        }
                    }
                    section("Team sync") { teamRows }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 0) {
                    section("Menu bar") {
                        row("Show today's total", detail: "Rounded (2h), full (2h 05m) or decimal (2.1h)") {
                            Picker("", selection: Binding(
                                get: { tracker.menuBarDisplay },
                                set: { tracker.menuBarDisplay = $0 })) {
                                ForEach(MenuBarDisplay.allCases) { Text($0 == .off ? "Off" : $0.label).tag($0) }
                            }
                        }
                        row("Daily goal", detail: "Shown as progress on the Dashboard", last: true) {
                            Picker("", selection: Binding(
                                get: { tracker.dailyGoalHours },
                                set: { tracker.dailyGoalHours = $0 })) {
                                Text("Off").tag(0.0)
                                ForEach([2.0, 3, 4, 5, 6, 7, 8, 10], id: \.self) { Text("\(Int($0)) hours").tag($0) }
                            }
                        }
                    }
                    section("Permissions") {
                        row("Accessibility", detail: "Needed for Premiere Pro and After Effects", last: true) {
                            if tracker.accessibilityTrusted {
                                Label("Allowed", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green).font(.system(size: 13, weight: .medium))
                            } else {
                                Button("Open Settings…") { tracker.openAccessibilitySettings() }
                            }
                        }
                    }
                    section("Data") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Stored in one file on this Mac").font(.system(size: 13, weight: .medium))
                            Text(dataDetail).font(.system(size: 12)).foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Button("Export CSV…") { tracker.exportCSV() }
                                Button("Show in Finder") { tracker.revealData() }
                            }
                            .padding(.top, 8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                    }
                    section("Updates") {
                        row("Check for updates automatically",
                            detail: updater.isConfigured ? lastCheckedText : "Not available in this build") {
                            Toggle("", isOn: Binding(get: { updater.automaticallyChecks },
                                                     set: { updater.automaticallyChecks = $0 }))
                                .disabled(!updater.isConfigured)
                        }
                        row("Download and install in the background",
                            detail: "Applied the next time Trimtime restarts") {
                            Toggle("", isOn: Binding(get: { updater.automaticallyDownloads },
                                                     set: { updater.automaticallyDownloads = $0 }))
                                .disabled(!updater.isConfigured || !updater.automaticallyChecks)
                        }
                        row("Check now", last: true) {
                            Button("Check for Updates…") { updater.checkForUpdates() }
                                .disabled(!updater.canCheck)
                        }
                    }
                    Text("Trimtime \(version) · Open source")
                        .font(.system(size: 12)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 28).padding(.top, 6).padding(.bottom, 28)
        }
        .onAppear {
            let all = tracker.store?.sessions(from: .distantPast, to: .distantFuture) ?? []
            ui.wrappedValue = SettingsUI(sessionCount: all.count, since: all.first?.start)
        }
        .sheet(item: ui.projectedValue.sheet) { sheet in
            switch sheet {
            case .join: JoinTeamSheet()
            case .projects: SharedProjectsSheet()
            case .words: PrivateWordsSheet()
            case .name: TeamNameSheet()
            }
        }
        .confirmationDialog("Disconnect from the team?", isPresented: ui.projectedValue.leaving) {
            Button("Disconnect") { leave(removingTime: false) }
            Button("Disconnect and Remove My Time", role: .destructive) { leave(removingTime: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tracking carries on. Time you already shared stays on the team dashboard unless you remove it.")
        }
    }

    // MARK: Team sync

    @ViewBuilder private var teamRows: some View {
        if team.isJoined {
            row(teamTitle, detail: teamDetail) {
                if case .rejected = team.status {
                    Button("Join Again…") { ui.wrappedValue.sheet = .join }
                } else {
                    Button("Disconnect…") { ui.wrappedValue.leaving = true }
                }
            }
            row("Share project time", detail: "Off pauses syncing, not tracking. On catches up") {
                Toggle("", isOn: Binding(get: { team.isSharing }, set: { team.isSharing = $0 }))
            }
            row("Your name", detail: "Shown as \(team.name) on projects you worked on") {
                Button("Change…") { ui.wrappedValue.sheet = .name }
            }
            row("Shared projects", detail: sharedDetail) {
                Button("Choose…") { ui.wrappedValue.sheet = .projects }
            }
            privateWordsRow
            row("Share earlier history", detail: "Off shares only time from the day you joined") {
                Toggle("", isOn: Binding(get: { team.sharesHistory }, set: { team.sharesHistory = $0 }))
            }
        } else {
            row("Share project time with your team", detail: ui.wrappedValue.teamError ?? "Off. Needs your team's own server") {
                Button("Join…") { ui.wrappedValue.sheet = .join }
            }
            privateWordsRow   // so nothing private is sent on joining
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("What gets sent").font(.system(size: 13, weight: .medium))
            Text("One total per project and day, like “Hotel Launch, 17 Dec, 2h”. Your name is listed on the project, never with your hours. Start and end times, breaks, apps and file paths are never sent.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }

    private var privateWordsRow: some View {
        row("Private keywords", detail: team.privateWords.isEmpty ? "Projects with these words stay on this Mac"
                                                                  : team.privateWords.joined(separator: ", ")) {
            Button(team.privateWords.isEmpty ? "Add…" : "Edit…") { ui.wrappedValue.sheet = .words }
        }
    }

    private var teamTitle: String {
        if !team.isSharing { return "Paused" }
        switch team.status {
        case .rejected: return "Not connected"
        case .failed: return "Waiting for the server"
        default: return "Connected"
        }
    }

    private var teamDetail: String {
        if let error = ui.wrappedValue.teamError { return error }
        if !team.isSharing { return "Nothing is being sent" }
        switch team.status {
        case .synced(let date): return "Last synced at " + date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
        case .failed(let why): return why + ". Your time is safe here and is sent later"
        case .rejected(let why): return why
        default: return "Syncing…"
        }
    }

    private var sharedDetail: String {
        let all = team.choices
        let shared = all.filter { !team.hiddenProjects.contains($0.key) && !team.isPrivate($0.name) }.count
        return "\(shared) of \(all.count). The others stay on this Mac"
    }

    private func leave(removingTime: Bool) {
        ui.wrappedValue.teamError = nil
        Task { @MainActor in
            do { try await team.leave(removingTime: removingTime) } catch {
                ui.wrappedValue.teamError = "Still connected: " + error.localizedDescription
            }
        }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }

    private var dataDetail: String {
        var text = team.isJoined ? "Only the totals described under Team sync are shared." : "Nothing is sent anywhere."
        let s = ui.wrappedValue
        if let since = s.since {
            text += " \(s.sessionCount) session\(s.sessionCount == 1 ? "" : "s") since \(since.formatted(.dateTime.day().month(.abbreviated)))."
        }
        return text
    }

    private func appDetail(_ editor: Editor) -> String? {
        if !editor.isInstalled { return "Not installed" }
        if editor.tracksAppOnly { return "Tracked as time in the app" }
        return nil
    }

    // MARK: Layout pieces

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.leading, 6)
            VStack(spacing: 0) { content() }
                .padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        }
        .padding(.bottom, 22)
    }

    private var lastCheckedText: String {
        guard let d = updater.lastChecked else { return "Never checked" }
        return "Last checked " + d.formatted(.relative(presentation: .named))
    }

    private func row<Control: View>(_ title: String, detail: String? = nil, last: Bool = false,
                                    @ViewBuilder control: () -> Control) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13))
                    if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                control()
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .pickerStyle(.menu)
                    .fixedSize()
            }
            .padding(.vertical, 11)
            if !last { Divider().opacity(0.6) }
        }
    }
}
