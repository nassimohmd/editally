import Foundation
import SQLite3

/// A project as shown to the user, after renames and merges.
struct ProjectInfo: Identifiable, Hashable {
    var id: String { key }
    var key: String
    var editor: String
    var detectedName: String
    var displayName: String?
    var archived: Bool
    var lastSeen: Date
    var seconds: TimeInterval
    var mergedCount: Int
    var name: String { displayName ?? detectedName }
}

/// Time on one project within a period.
struct ProjectTotal: Identifiable {
    var id: String { key }
    var key: String
    var name: String
    var editor: String
    var archived: Bool
    var seconds: TimeInterval
}

/// One session, with the project it currently belongs to.
struct SessionRow: Identifiable, Hashable {
    var id: Int64
    var rawKey: String
    var projectKey: String
    var projectName: String
    var editor: String
    var start: Date
    var end: Date
    /// Set, though maybe empty, on time added by hand. Its start and end are made up; only the
    /// day and the length mean anything.
    var note: String?
    var isAdded: Bool { note != nil }
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Local SQLite store. Everything stays in one file in Application Support.
///
/// Sessions keep the raw project key they were recorded with. Renames, merges and
/// archiving live in the `projects` table, so every tidy-up can be undone.
final class Store {
    let url: URL
    private var db: OpaquePointer?

    /// SQL for the project a session counts towards, after merges.
    private static let effectiveKey = "COALESCE(p.merged_into, s.project_key)"

    /// `directory` is only passed by tests.
    init(directory: URL? = nil) throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = directory ?? support.appendingPathComponent("Trimtime", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("tracker.sqlite")
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            throw NSError(domain: "Store", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot open \(url.path)"])
        }
        try exec("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS sessions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                editor TEXT NOT NULL,
                project_key TEXT NOT NULL,
                project_name TEXT NOT NULL,
                start REAL NOT NULL,
                end REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS sessions_start ON sessions(start);
            CREATE TABLE IF NOT EXISTS projects (
                key TEXT PRIMARY KEY,
                editor TEXT NOT NULL,
                name TEXT NOT NULL,
                display_name TEXT,
                merged_into TEXT,
                archived INTEGER NOT NULL DEFAULT 0,
                last_seen REAL NOT NULL DEFAULT 0
            );
            INSERT OR IGNORE INTO projects (key, editor, name, last_seen)
                SELECT project_key, MAX(editor), MAX(project_name), MAX(end) FROM sessions GROUP BY project_key;
            CREATE TABLE IF NOT EXISTS imports (source TEXT PRIMARY KEY, last_id INTEGER NOT NULL);
            """)
        var hasNotes = false
        run("SELECT 1 FROM pragma_table_info('sessions') WHERE name = 'note'") { _ in hasNotes = true }
        if !hasNotes { try exec("ALTER TABLE sessions ADD COLUMN note TEXT") }
        for name in directory == nil ? ["EditorTime", "Editally"] : [] {
            do { try importHistory(from: support.appendingPathComponent(name, isDirectory: true), named: name) } catch {
                NSLog("Trimtime could not import \(name): \(error.localizedDescription)")
                importProblem = "Your \(name) history couldn't be brought over yet. It's safe where it is; Trimtime tries again next time it opens."
            }
        }
        try exec("UPDATE projects SET archived = 1 WHERE key LIKE '%#none'")
    }

    /// Set when history from an earlier version couldn't be read.
    private(set) var importProblem: String?

    /// Copies history from one of the app's earlier names. The old folder is only read, so it stays
    /// as a backup. Each session comes over once, and time that is already here is never added twice.
    private func importHistory(from folder: URL, named source: String) throws {
        let files = FileManager.default
        let old = folder.appendingPathComponent("tracker.sqlite")
        guard files.fileExists(atPath: old.path) else { return }
        let icons = folder.appendingPathComponent("Icons"), ours = url.deletingLastPathComponent().appendingPathComponent("Icons")
        if files.fileExists(atPath: icons.path), !files.fileExists(atPath: ours.path) { try? files.copyItem(at: icons, to: ours) }

        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        try exec("ATTACH \(quoted(old.path)) AS old")
        defer { try? exec("DETACH old") }
        var last: Int64 = 0
        run("SELECT last_id FROM imports WHERE source = ?", [source]) { last = sqlite3_column_int64($0, 0) }
        do {
            try exec("""
                BEGIN IMMEDIATE;
                INSERT INTO main.projects (key, editor, name, display_name, merged_into, archived, last_seen)
                    SELECT key, editor, name, display_name, merged_into, archived, last_seen FROM old.projects
                    WHERE \(last) = 0 OR key IN (SELECT project_key FROM old.sessions WHERE id > \(last))
                    ON CONFLICT(key) DO UPDATE SET display_name = COALESCE(display_name, excluded.display_name);
                INSERT INTO main.sessions (editor, project_key, project_name, start, end)
                    SELECT o.editor, o.project_key, o.project_name, o.start, o.end FROM old.sessions o
                    WHERE o.id > \(last) AND NOT EXISTS
                        (SELECT 1 FROM main.sessions s WHERE s.start < o.end AND s.end > o.start)
                    ORDER BY o.start;
                INSERT OR REPLACE INTO main.imports
                    SELECT \(quoted(source)), MAX(\(last), COALESCE((SELECT MAX(id) FROM old.sessions), 0));
                COMMIT
                """)
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    // MARK: SQLite plumbing

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw NSError(domain: "Store", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    /// Prepares, binds, steps through rows and finalizes in one go.
    private func run(_ sql: String, _ args: [Any?] = [], row: ((OpaquePointer?) -> Void)? = nil) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            NSLog("Trimtime SQL error: \(String(cString: sqlite3_errmsg(db))) in \(sql)")
            return
        }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            case let v as Bool: sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as Date: sqlite3_bind_double(stmt, idx, v.timeIntervalSince1970)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        while sqlite3_step(stmt) == SQLITE_ROW { row?(stmt) }
    }

    private func text(_ stmt: OpaquePointer?, _ i: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, i) else { return nil }
        return String(cString: c)
    }

    private func date(_ stmt: OpaquePointer?, _ i: Int32) -> Date {
        Date(timeIntervalSince1970: sqlite3_column_double(stmt, i))
    }

    // MARK: Tracking writes

    func startSession(editor: String, projectKey: String, projectName: String, at date: Date) -> Int64 {
        run("""
            INSERT INTO projects (key, editor, name, last_seen) VALUES (?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET name = excluded.name, last_seen = excluded.last_seen
            """, [projectKey, editor, projectName, date])
        run("INSERT INTO sessions (editor, project_key, project_name, start, end) VALUES (?, ?, ?, ?, ?)",
            [editor, projectKey, projectName, date, date])
        return sqlite3_last_insert_rowid(db)
    }

    func extendSession(id: Int64, to date: Date) {
        run("UPDATE sessions SET end = ? WHERE id = ?", [date, id])
    }

    /// Drops sessions shorter than `minimum` seconds (a quick click through an editor).
    func pruneShortSessions(minimum: TimeInterval, before date: Date) {
        run("DELETE FROM sessions WHERE (end - start) < ? AND end < ?", [minimum, date])
    }

    /// For name-only detections: the most recent existing project with this editor and name.
    func findProjectKey(editor: String, name: String) -> String? {
        var key: String?
        run("""
            SELECT key FROM projects WHERE editor = ? AND (name = ? OR display_name = ?)
            AND key NOT LIKE 'resolve-title:%' AND key NOT LIKE 'prproj:%' AND key NOT LIKE 'aep:%'
            ORDER BY last_seen DESC LIMIT 1
            """, [editor, name, name]) { key = self.text($0, 0) }
        return key
    }

    /// The project a raw key counts towards after merges.
    func effectiveKey(for raw: String) -> String {
        var key = raw
        run("SELECT merged_into FROM projects WHERE key = ? AND merged_into IS NOT NULL", [raw]) { key = self.text($0, 0) ?? raw }
        return key
    }

    // MARK: Totals

    func totals(since: Date) -> [ProjectTotal] {
        var rows: [ProjectTotal] = []
        run("""
            SELECT t.k, COALESCE(pr.display_name, pr.name, t.fallback), COALESCE(pr.editor, t.editor),
                   COALESCE(pr.archived, 0), t.secs
            FROM (
                SELECT \(Self.effectiveKey) AS k, MAX(s.project_name) AS fallback, MAX(s.editor) AS editor,
                       SUM(s.end - MAX(s.start, ?1)) AS secs
                FROM sessions s LEFT JOIN projects p ON p.key = s.project_key
                WHERE s.end > ?1 GROUP BY k
            ) t LEFT JOIN projects pr ON pr.key = t.k
            ORDER BY t.secs DESC
            """, [since]) { st in
            rows.append(ProjectTotal(key: self.text(st, 0) ?? "", name: self.text(st, 1) ?? "?",
                                     editor: self.text(st, 2) ?? "", archived: sqlite3_column_int(st, 3) != 0,
                                     seconds: sqlite3_column_double(st, 4)))
        }
        return rows
    }

    // MARK: Projects

    func projects() -> [ProjectInfo] {
        var rows: [ProjectInfo] = []
        run("""
            SELECT pr.key, pr.editor, pr.name, pr.display_name, pr.archived, pr.last_seen,
                   COALESCE((SELECT SUM(s.end - s.start) FROM sessions s LEFT JOIN projects p ON p.key = s.project_key
                             WHERE \(Self.effectiveKey) = pr.key), 0),
                   (SELECT COUNT(*) FROM projects c WHERE c.merged_into = pr.key)
            FROM projects pr WHERE pr.merged_into IS NULL ORDER BY pr.last_seen DESC
            """) { st in
            rows.append(ProjectInfo(key: self.text(st, 0) ?? "", editor: self.text(st, 1) ?? "",
                                    detectedName: self.text(st, 2) ?? "", displayName: self.text(st, 3),
                                    archived: sqlite3_column_int(st, 4) != 0, lastSeen: self.date(st, 5),
                                    seconds: sqlite3_column_double(st, 6), mergedCount: Int(sqlite3_column_int(st, 7))))
        }
        return rows
    }

    func rename(key: String, to name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        run("UPDATE projects SET display_name = ? WHERE key = ?", [(trimmed?.isEmpty ?? true) ? nil : trimmed, key])
    }

    /// Merges `sources` (and anything already merged into them) into `target`.
    func merge(_ sources: [String], into target: String) {
        for source in sources where source != target {
            run("UPDATE projects SET merged_into = ? WHERE key = ? OR merged_into = ?", [target, source, source])
        }
        run("UPDATE projects SET merged_into = NULL WHERE key = ?", [target])
    }

    /// Undoes merges into `key`.
    func split(_ key: String) {
        run("UPDATE projects SET merged_into = NULL WHERE merged_into = ?", [key])
    }

    func setArchived(_ keys: [String], _ archived: Bool) {
        for key in keys { run("UPDATE projects SET archived = ? WHERE key = ?", [archived, key]) }
    }

    // MARK: Sessions

    func sessions(from: Date, to: Date) -> [SessionRow] {
        var rows: [SessionRow] = []
        run("""
            SELECT s.id, s.project_key, \(Self.effectiveKey) AS k, s.editor, s.start, s.end,
                   COALESCE((SELECT COALESCE(t.display_name, t.name) FROM projects t WHERE t.key = \(Self.effectiveKey)), s.project_name), s.note
            FROM sessions s LEFT JOIN projects p ON p.key = s.project_key
            WHERE s.end > ? AND s.start < ? ORDER BY s.start
            """, [from, to]) { st in
            rows.append(SessionRow(id: sqlite3_column_int64(st, 0), rawKey: self.text(st, 1) ?? "",
                                   projectKey: self.text(st, 2) ?? "", projectName: self.text(st, 6) ?? "?",
                                   editor: self.text(st, 3) ?? "", start: self.date(st, 4), end: self.date(st, 5), note: self.text(st, 7)))
        }
        return rows
    }

    static let mostAddedMinutes = 600

    /// Adds minutes to a project on a day, for work that wasn't tracked. They are placed so they
    /// never cross midnight: up to now for today, from noon for an earlier day.
    func addTime(minutes: Int, to project: ProjectInfo, on day: Date, note: String, now: Date = Date(), calendar: Calendar = .current) {
        let length = TimeInterval(min(max(minutes, 1), Self.mostAddedMinutes) * 60)
        let midnight = calendar.startOfDay(for: day)
        var start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: midnight) ?? midnight
        if calendar.isDate(day, inSameDayAs: now) { start = max(midnight, now.addingTimeInterval(-length)) }
        run("INSERT INTO sessions (editor, project_key, project_name, start, end, note) VALUES (?, ?, ?, ?, ?, ?)",
            [project.editor, project.key, project.detectedName, start, start.addingTimeInterval(length),
             note.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    /// Adds a session by hand (time you forgot to track).
    func addSession(project: ProjectInfo, start: Date, end: Date) {
        run("INSERT INTO sessions (editor, project_key, project_name, start, end) VALUES (?, ?, ?, ?, ?)",
            [project.editor, project.key, project.detectedName, start, end])
    }

    func updateSession(id: Int64, project: ProjectInfo, start: Date, end: Date) {
        run("UPDATE sessions SET editor = ?, project_key = ?, project_name = ?, start = ?, end = ? WHERE id = ?",
            [project.editor, project.key, project.detectedName, start, end, id])
    }

    func deleteSession(id: Int64) {
        run("DELETE FROM sessions WHERE id = ?", [id])
    }

    // MARK: Export

    func exportCSV(to url: URL) throws {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = .current
        func esc(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["editor,project,project_path,start,end,minutes,added_by_hand,note"]
        for s in sessions(from: .distantPast, to: .distantFuture) {
            lines.append([esc(s.editor), esc(s.projectName), esc(s.projectKey),
                          iso.string(from: s.start), iso.string(from: s.end),
                          String(format: "%.1f", s.duration / 60),
                          s.isAdded ? "yes" : "", esc(s.note ?? "")].joined(separator: ","))
        }
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
