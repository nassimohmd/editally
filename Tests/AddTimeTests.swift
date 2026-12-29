import AppKit
import SQLite3
import SwiftUI

// Run with scripts/test.sh. Uses throwaway databases; never touches your Trimtime data.

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAILED (line \(line)): \(what)") }
}

@main
@MainActor
struct AddTimeTests {
    static let cal = Calendar.current
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("trimtime-tests-\(UUID().uuidString)")
    }
    static func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 3, day: d, hour: h, minute: m))! }
    static func track(_ store: Store, _ name: String, _ from: Date, _ to: Date) {
        store.extendSession(id: store.startSession(editor: Editor.resolve.rawValue, projectKey: name, projectName: name, at: from), to: to)
    }
    static func project(_ store: Store, _ key: String) -> ProjectInfo { store.projects().first { $0.key == key }! }

    static func main() throws {
        try placing()
        try counting()
        try sharing()
        try upgrading()
        if let path = ProcessInfo.processInfo.environment["SNAPSHOT"] { try snapshot(to: path) }
        print(failures == 0 ? "All passed" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    /// Always the right length, and always on the chosen day.
    static func placing() throws {
        let store = try Store(directory: folder())
        track(store, "Hotel", at(1, 9), at(1, 10))
        let hotel = project(store, "Hotel")
        func added(_ minutes: Int, _ day: Date, now: Date) -> SessionRow {
            store.addTime(minutes: minutes, to: hotel, on: day, note: "  Call ", now: now)
            let row = store.sessions(from: .distantPast, to: .distantFuture).filter(\.isAdded).max { $0.id < $1.id }!
            return row
        }
        for (minutes, day, now) in [(15, at(10, 15), at(10, 15)), (60, at(10, 0, 10), at(10, 0, 10)), (600, at(9, 23, 59), at(10, 8)),
                                    (600, at(10, 23, 59), at(10, 23, 59)), (1, at(2, 0), at(10, 8))] {
            let row = added(minutes, day, now: now)
            check(row.duration == TimeInterval(minutes * 60), "\(minutes) min kept")
            check(cal.isDate(row.start, inSameDayAs: day) && cal.isDate(row.end.addingTimeInterval(-1), inSameDayAs: day), "\(minutes) min on its day")
            check(row.note == "Call", "note trimmed")
        }
        check(added(5000, at(3, 9), now: at(10, 8)).duration == 36_000, "capped at 10 hours")
    }

    static func counting() throws {
        let store = try Store(directory: folder())
        let today = cal.startOfDay(for: Date())
        track(store, "Hotel", today, today.addingTimeInterval(1800))
        track(store, "Alias", today, today.addingTimeInterval(60))
        store.addTime(minutes: 45, to: project(store, "Hotel"), on: Date(), note: "Client, \"call\"")
        store.addTime(minutes: 10, to: project(store, "Alias"), on: Date(), note: "")
        check(store.totals(since: today).first { $0.key == "Hotel" }?.seconds == 4500, "in today's total")
        check(project(store, "Hotel").seconds == 4500, "in the project's total")
        let day = DashboardStats.compute(.today, store: store), week = DashboardStats.compute(.week, store: store)
        check(day.total == 5160 && week.total == 5160, "on the dashboard")
        check(day.buckets.reduce(0) { $0 + $1.seconds } == 1860, "not in the hourly chart")
        check(week.buckets.reduce(0) { $0 + $1.seconds } == 5160, "in the daily chart")
        store.merge(["Alias"], into: "Hotel")
        check(project(store, "Hotel").seconds == 5160, "follows a merge")
        let csv = folder().appendingPathExtension("csv")
        try store.exportCSV(to: csv)
        let text = try String(contentsOf: csv, encoding: .utf8)
        check(text.contains("45.0,yes,\"Client, \"\"call\"\"\"") && text.contains("30.0,,\"\""), "in the CSV")
        store.pruneShortSessions(minimum: 10, before: .distantFuture)
        let row = store.sessions(from: today, to: .distantFuture).first { $0.note?.isEmpty == false }!
        store.deleteSession(id: row.id)
        check(project(store, "Hotel").seconds == 2460, "can be deleted")
    }

    static func sharing() throws {
        let store = try Store(directory: folder())
        track(store, "Hotel", at(5, 9), at(5, 10))
        track(store, "Secret film", at(5, 11), at(5, 12))
        for name in ["Hotel", "Secret film"] { store.addTime(minutes: 30, to: project(store, name), on: at(5, 9), note: "private words") }
        func days(since: String? = nil) -> TeamSync.Days {
            TeamSync.dailyTotals(store.sessions(from: .distantPast, to: .distantFuture), hidden: [], privateWords: ["secret"], since: since)
        }
        check(days() == ["2026-03-05": ["Hotel": 5400]], "sent as part of the day's total, private projects stay")
        check(days(since: "2026-03-06").isEmpty, "days before joining stay")
        for _ in 1...3 { store.addTime(minutes: 600, to: project(store, "Hotel"), on: at(5, 9), note: "") }
        check(days()["2026-03-05"]?["Hotel"] == 86_400, "never more than a day, which the server would refuse")
    }

    /// A database from 0.4.0 gains the column once and keeps its time.
    static func upgrading() throws {
        let dir = folder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("tracker.sqlite").path, &db)
        sqlite3_exec(db, """
            CREATE TABLE sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, editor TEXT NOT NULL, project_key TEXT NOT NULL,
                project_name TEXT NOT NULL, start REAL NOT NULL, end REAL NOT NULL);
            INSERT INTO sessions (editor, project_key, project_name, start, end) VALUES ('resolve', 'old', 'Old', 1000, 4600);
            """, nil, nil, nil)
        sqlite3_close(db)
        for _ in 1...2 {
            let store = try Store(directory: dir)
            let rows = store.sessions(from: .distantPast, to: .distantFuture)
            check(rows.count == 1 && rows[0].duration == 3600 && !rows[0].isAdded, "old time kept")
        }
        let store = try Store(directory: dir)
        store.addTime(minutes: 5, to: project(store, "old"), on: Date(), note: "")
        check(project(store, "old").seconds == 3900, "can add after upgrading")
    }

    static func snapshot(to path: String) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let store = try Store(directory: folder()), today = cal.startOfDay(for: Date())
        for (i, name) in ["Harbour Film", "Kite Brand"].enumerated() {
            track(store, name, today.addingTimeInterval(Double(9 + 2 * i) * 3600), today.addingTimeInterval(Double(10 + 2 * i) * 3600 + 900))
        }
        store.addTime(minutes: 45, to: project(store, "Harbour Film"), on: Date(), note: "Client call")
        let tracker = Tracker(preview: store), projects = store.projects()
        let sessions = SessionsModel(), nav = Navigation()
        nav.period = .today
        try draw(MenuView().environmentObject(tracker), 340, 460, to: path + "-menu.png")
        try draw(AddTimeForm(projects: projects) {}.environmentObject(tracker).padding(20), 340, 260, to: path + "-form.png")
        try draw(SessionsView().environmentObject(tracker).environmentObject(nav).environmentObject(sessions), 1000, 420, to: path + "-sessions.png")
    }

    static func draw(_ content: some View, _ width: CGFloat, _ height: CGFloat, to path: String) throws {
        let view = NSHostingView(rootView: content.frame(width: width, height: height).background(Color(white: 0.13)).environment(\.colorScheme, .dark))
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}
