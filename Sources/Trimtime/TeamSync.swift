import Foundation
import SwiftUI

/// Sends one total per project and day to the team's own server. Off until you join a team.
///
/// Start and end times, breaks, apps and file paths never leave this Mac. Each sync works the
/// totals out from the local database and sends the days that differ from what the server last
/// confirmed, so time offline, renames, merges and deleted sessions all catch up by themselves.
@MainActor
final class TeamSync: ObservableObject {
    static let shared = TeamSync()

    /// day ("2026-12-31") → project name → seconds
    typealias Days = [String: [String: Int]]

    enum Status: Equatable {
        case notJoined, waiting, syncing, synced(Date), failed(String)
        /// The server no longer accepts this Mac's token; joining again fixes it.
        case rejected(String)
    }

    /// What the server has from this Mac, and the token it gave us. Kept beside the database.
    private struct Saved: Codable {
        var server = ""
        var token: String?
        var sent: Days = [:]
        var lastSync: Date?
        /// Where the server was after the last sync. Nil with a server from before this existed.
        var position: Position?
        /// The server's data isn't what it was, so everything has to go again.
        var resend: Bool?
    }

    /// Names the server's database and counts this Mac's syncs with it; each sync adds one.
    struct Position: Codable, Equatable { var instance: String; var syncs: Int }

    /// The fields older servers don't send are optional.
    private struct Reply: Decodable {
        var token: String?, new: Bool?
        var instance: String?, syncs: Int?
        var position: Position? {
            guard let instance, let syncs else { return nil }
            return Position(instance: instance, syncs: syncs)
        }
    }

    struct Failure: LocalizedError {
        var code = 0
        var errorDescription: String?
    }

    @Published private(set) var status: Status = .notJoined
    private var saved = Saved()
    private var file: URL?
    private weak var store: Store?
    private var timer: Timer?
    private var nextTry = Date.distantPast
    private var failures = 0
    private var running = false
    private let defaults: UserDefaults
    private let session: URLSession

    nonisolated static let syncEvery: TimeInterval = 5 * 60

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
    }

    func start(store: Store?) {
        guard let store else { return }
        self.store = store
        let url = store.url.deletingLastPathComponent().appendingPathComponent("team-sync.json")
        file = url
        if let data = try? Data(contentsOf: url), let old = try? JSONDecoder().decode(Saved.self, from: data) { saved = old }
        if isJoined { status = saved.lastSync.map(Status.synced) ?? .waiting }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, Date() >= self.nextTry else { return }
                await self.sync()
            }
        }
        timer?.tolerance = 10
    }

    // MARK: Settings

    var isJoined: Bool { saved.token != nil }
    var server: String { saved.server }

    var name: String {
        get { defaults.string(forKey: "teamName") ?? NSFullUserName() }
        set { set(Self.clean(newValue), "teamName") }
    }

    /// Off pauses syncing. Tracking carries on, and the time is sent once this is back on.
    var isSharing: Bool {
        get { defaults.object(forKey: "teamSharing") as? Bool ?? true }
        set { set(newValue, "teamSharing") }
    }

    /// Off shares time from the day you joined; on also shares everything before it.
    var sharesHistory: Bool {
        get { defaults.bool(forKey: "teamSharesHistory") }
        set { set(newValue, "teamSharesHistory") }
    }

    /// Projects that stay on this Mac.
    var hiddenProjects: Set<String> {
        get { Set(defaults.stringArray(forKey: "teamHiddenProjects") ?? []) }
        set { set(newValue.sorted(), "teamHiddenProjects") }
    }

    /// Projects with one of these words in their name stay on this Mac, new ones included.
    var privateWords: [String] {
        get { defaults.stringArray(forKey: "teamPrivateWords") ?? [] }
        set { set(newValue, "teamPrivateWords") }
    }

    func isPrivate(_ name: String) -> Bool { Self.matches(name, words: privateWords) }

    /// Adds what was typed; commas separate several. Says nothing about ones already covered.
    func addPrivateWords(_ text: String) {
        var words = privateWords
        for part in text.split(separator: ",") {
            let word = Self.clean(String(part))
            guard !Self.spaced(word).isEmpty, !words.contains(where: { Self.spaced($0) == Self.spaced(word) }) else { continue }
            words.append(word)
        }
        if words != privateWords { privateWords = words }
    }

    private var joinedDay: String { defaults.string(forKey: "teamJoinedDay") ?? Self.day(Date()) }

    /// Identifies this Mac to the server. Random, so it says nothing about the Mac.
    private var machine: String {
        if let id = defaults.string(forKey: "teamMachine") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "teamMachine")
        return id
    }

    private func set(_ value: Any, _ key: String) {
        objectWillChange.send()
        defaults.set(value, forKey: key)
        syncSoon()
    }

    /// Projects you can choose to share or keep to yourself.
    var choices: [ProjectInfo] {
        (store?.projects() ?? []).filter { !Self.isPlaceholder($0.key) && $0.seconds > 0 }
    }

    // MARK: Joining and leaving

    func join(server text: String, teamKey: String, name newName: String) async throws {
        guard let base = Self.serverURL(text) else { throw Failure(errorDescription: "Enter the server's address, like http://nas.local:8092") }
        let newName = Self.clean(newName)
        guard !newName.isEmpty else { throw Failure(errorDescription: "Enter your name.") }

        let data = try await send("POST", "api/sync/join", to: base, token: nil,
                                  body: ["teamKey": teamKey.trimmingCharacters(in: .whitespacesAndNewlines),
                                         "machine": machine, "name": newName])
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), let token = reply.token, let isNew = reply.new else {
            throw Failure(errorDescription: "That address isn't a Trimtime team server.")
        }
        // A server that knows this Mac still has its time; a new one has none of it. The instance ID
        // tells whether it is the same server, also when it moved to another address.
        let isSame: Bool
        if let old = saved.position, let here = reply.position {
            isSame = old.instance == here.instance
            if isSame, old.syncs != here.syncs { saved.resend = true }
        } else {
            isSame = saved.server == base.absoluteString
        }
        if isNew || !isSame {
            saved.sent = [:]
            saved.resend = nil
            defaults.set(Self.day(Date()), forKey: "teamJoinedDay")
        }
        saved.server = base.absoluteString
        saved.token = token
        saved.position = reply.position
        saved.lastSync = nil
        save()
        defaults.set(newName, forKey: "teamName")
        defaults.set(true, forKey: "teamSharing")
        failures = 0
        status = .waiting
        await sync()
    }

    /// Stops syncing. With `removingTime`, the server first deletes everything this Mac sent.
    func leave(removingTime: Bool) async throws {
        if removingTime, let token = saved.token, let base = URL(string: saved.server) {
            _ = try await send("DELETE", "api/sync/device", to: base, token: token, body: nil)
            saved.sent = [:]
        }
        saved.token = nil
        saved.lastSync = nil
        save()
        status = .notJoined
    }

    // MARK: Syncing

    /// Syncs a few seconds from now, after a change. Several changes in a row sync once.
    func syncSoon() {
        guard isJoined, failures == 0 else { return }
        nextTry = min(nextTry, Date().addingTimeInterval(3))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            Task { @MainActor in
                guard let self, Date() >= self.nextTry else { return }
                await self.sync()
            }
        }
    }

    func sync() async {
        guard let store, let token = saved.token, let base = URL(string: saved.server),
              isSharing, !running else { return }
        if case .rejected = status { return }
        running = true
        defer { running = false }
        nextTry = Date().addingTimeInterval(Self.syncEvery)

        let now = Self.dailyTotals(store.sessions(from: .distantPast, to: .distantFuture),
                                   hidden: hiddenProjects, privateWords: privateWords, since: sharesHistory ? nil : joinedDay)
        let sentName = name
        status = .syncing
        do {
            // Once, and a second time with everything if the server turns out to have lost some of it.
            for _ in 1...2 {
                let everything = saved.resend == true
                let changed = Self.changes(from: saved.sent, to: now, everything: everything)
                let days = changed.mapValues { $0.map { ["project": $0.key, "seconds": $0.value] as [String: Any] } }
                let data = try await send("PUT", "api/sync/days", to: base, token: token, body: ["name": sentName, "days": days])
                guard saved.token == token else { return }   // left the team meanwhile
                let here = (try? JSONDecoder().decode(Reply.self, from: data))?.position
                for (day, projects) in changed { saved.sent[day] = projects.isEmpty ? nil : projects }
                saved.resend = !everything && Self.lostData(before: saved.position, after: here) ? true : nil
                saved.position = here
                if saved.resend == nil { break }
                save()   // remembered, in case the second one fails
            }
            saved.lastSync = Date()
            save()
            failures = 0
            status = .synced(Date())
        } catch {
            guard saved.token == token else { return }
            if let f = error as? Failure, f.code == 401 {
                status = .rejected(f.localizedDescription)
                return
            }
            // Offline is normal on a laptop: try again after 1, 2, 4… up to 15 minutes.
            failures += 1
            nextTry = Date().addingTimeInterval(min(15 * 60, 60 * pow(2, Double(min(failures, 5) - 1))))
            status = .failed(error.localizedDescription)
        }
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(saved) else { return }
        do {
            try data.write(to: file, options: .atomic)
            // It holds this Mac's token, so only you can read it.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            NSLog("Trimtime could not save \(file.path): \(error.localizedDescription)")
        }
    }

    private func send(_ method: String, _ path: String, to base: URL, token: String?, body: [String: Any]?) async throws -> Data {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Failure(errorDescription: "Can't reach the server at \(base.host ?? base.absoluteString)")
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw Failure(code: code, errorDescription: message ?? "The server answered with an error (\(code)).")
        }
        return data
    }

    // MARK: Working out what to send

    /// "No project open" time recorded by earlier versions; not a project.
    nonisolated static func isPlaceholder(_ key: String) -> Bool { key.hasSuffix("#none") }

    nonisolated static func day(_ date: Date, calendar: Calendar = .current) -> String {
        // Always Gregorian years, whatever calendar the Mac shows.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Adds sessions up per local day and project name. A session over midnight counts to both days.
    nonisolated static func dailyTotals(_ sessions: [SessionRow], hidden: Set<String>, privateWords: [String] = [],
                                        since: String?, calendar: Calendar = .current) -> Days {
        var exact: [String: [String: TimeInterval]] = [:]
        var known: [String: Bool] = [:]
        for s in sessions where !isPlaceholder(s.projectKey) && !hidden.contains(s.projectKey) {
            let isPrivate = known[s.projectName] ?? matches(s.projectName, words: privateWords)
            known[s.projectName] = isPrivate
            if isPrivate { continue }
            var from = s.start
            while from < s.end {
                let dayStart = calendar.startOfDay(for: from)
                let next = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? s.end
                let to = min(next, s.end)
                let day = Self.day(from, calendar: calendar)
                if since == nil || day >= since! {
                    exact[day, default: [:]][s.projectName, default: 0] += to.timeIntervalSince(from)
                }
                from = to
            }
        }
        // The server refuses more than a day per day, which added time could reach.
        return exact.mapValues { $0.mapValues { min(86_400, Int($0)) }.filter { $0.value > 0 } }.filter { !$0.value.isEmpty }
    }

    /// Whole words only, so "art" doesn't match "Party". Capitals, accents and punctuation don't
    /// matter: "acme" matches "ACME_subs-1". A phrase has to appear as written.
    nonisolated static func matches(_ name: String, words: [String]) -> Bool {
        let name = " " + spaced(name) + " "
        return words.contains { let w = spaced($0); return !w.isEmpty && name.contains(" " + w + " ") }
    }

    /// "ACME_Subs-1" → "acme subs 1"
    nonisolated static func spaced(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Whether the server's data was replaced since the last sync, by a restored backup for example.
    /// A reply that got lost on the way looks the same; sending everything again does no harm.
    nonisolated static func lostData(before: Position?, after: Position?) -> Bool {
        guard let before, let after else { return false }
        return after.instance != before.instance || after.syncs != before.syncs + 1
    }

    /// The days to send: new or different ones (or all), and an empty one for each day that is gone.
    nonisolated static func changes(from old: Days, to new: Days, everything: Bool = false) -> Days {
        var out = everything ? new : new.filter { old[$0.key] != $0.value }
        for day in old.keys where new[day] == nil { out[day] = [:] }
        return out
    }

    /// Accepts "nas.local", "100.64.0.5:8092" or a full address.
    nonisolated static func serverURL(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let hasScheme = t.contains("://")
        if !hasScheme { t = "http://" + t }
        guard var c = URLComponents(string: t), ["http", "https"].contains(c.scheme?.lowercased() ?? ""),
              let host = c.host, !host.isEmpty else { return nil }
        if c.port == nil, !hasScheme { c.port = 8092 }
        c.path = ""; c.query = nil; c.fragment = nil; c.user = nil; c.password = nil
        return c.url
    }

    private nonisolated static func clean(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

// MARK: Sheets

struct JoinTeamSheet: View {
    struct UI { var server = "", key = "", name = "", error: String?, busy = false }
    @Environment(\.dismiss) private var dismiss
    private var ui: State<UI>

    init() {
        ui = State(initialValue: UI(server: TeamSync.shared.server, name: TeamSync.shared.name))
    }

    var body: some View {
        let s = ui.wrappedValue
        VStack(alignment: .leading, spacing: 12) {
            Text("Join your team").font(.headline)
            Text("Sends one total per project and day to your team's own server. All your projects are shared unless you choose otherwise in Settings.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            field("Server address") { TextField("nas.local:8092", text: ui.projectedValue.server) }
            field("Team key") { SecureField("From whoever runs the server", text: ui.projectedValue.key) }
            field("Your name") { TextField("Shown on projects you worked on", text: ui.projectedValue.name) }
            if let error = s.error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if s.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join", action: join).keyboardShortcut(.defaultAction)
                    .disabled(s.busy || s.server.isEmpty || s.key.isEmpty || s.name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            content().textFieldStyle(.roundedBorder)
        }
    }

    private func join() {
        let s = ui.wrappedValue
        ui.wrappedValue.busy = true
        ui.wrappedValue.error = nil
        Task { @MainActor in
            do {
                try await TeamSync.shared.join(server: s.server, teamKey: s.key, name: s.name)
                dismiss()
            } catch {
                ui.wrappedValue.error = error.localizedDescription
                ui.wrappedValue.busy = false
            }
        }
    }
}

struct SharedProjectsSheet: View {
    @ObservedObject private var team = TeamSync.shared
    @Environment(\.dismiss) private var dismiss
    private let projects = TeamSync.shared.choices

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shared projects").font(.headline)
            Text("Projects you turn off stay on this Mac, and time already sent for them is taken off the server. New projects are shared unless they have a private keyword.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(projects) { p in
                        let isPrivate = team.isPrivate(p.name)
                        Toggle(isOn: Binding(get: { !isPrivate && !team.hiddenProjects.contains(p.key) },
                                             set: { on in
                                                 if on { team.hiddenProjects.remove(p.key) } else { team.hiddenProjects.insert(p.key) }
                                             })) {
                            HStack(spacing: 6) {
                                Text(p.name).lineLimit(1).truncationMode(.middle)
                                if isPrivate { Text("Private keyword").font(.caption).foregroundStyle(.secondary).fixedSize() }
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(isPrivate)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(320, CGFloat(max(projects.count, 1)) * 26))
            if projects.isEmpty { Text("Nothing tracked yet.").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

struct PrivateWordsSheet: View {
    @ObservedObject private var team = TeamSync.shared
    @Environment(\.dismiss) private var dismiss
    private var text = State(initialValue: "")
    private let projects = TeamSync.shared.choices

    var body: some View {
        let words = team.privateWords
        let matching = projects.filter { team.isPrivate($0.name) }.map(\.name)
        VStack(alignment: .leading, spacing: 12) {
            Text("Private keywords").font(.headline)
            Text("Projects with one of these words in their name stay on this Mac, including new ones. They're still tracked and shown to you as usual. Time already sent for them is taken off the server.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Word or phrase", text: text.projectedValue).textFieldStyle(.roundedBorder).onSubmit(add)
                Button("Add", action: add).disabled(TeamSync.spaced(text.wrappedValue).isEmpty)
            }
            if !words.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(words, id: \.self) { word in
                            HStack {
                                Text(word).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button { team.privateWords.removeAll { $0 == word } } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove \(word)")
                            }
                            .frame(height: 30)
                            if word != words.last { Divider().opacity(0.6) }
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(height: min(186, CGFloat(words.count) * 31))
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
                Text(matching.isEmpty ? "No project matches yet." : "Staying on this Mac: " + matching.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Done") { add(); dismiss() }.keyboardShortcut(words.isEmpty || !text.wrappedValue.isEmpty ? nil : .defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func add() {
        team.addPrivateWords(text.wrappedValue)
        text.wrappedValue = ""
    }
}

struct TeamNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var text = State(initialValue: TeamSync.shared.name)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your name").font(.headline)
            TextField("Name", text: text.projectedValue).frame(width: 320)
            Text("Shown on projects you worked on, never with your hours.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { TeamSync.shared.name = text.wrappedValue; dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}
