// Package team stores the team's project time and serves it.
package team

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"sort"
	"strings"
	"time"
	"unicode"

	_ "modernc.org/sqlite"
)

var (
	ErrNotFound = errors.New("not found")
	ErrRevoked  = errors.New("this Mac was removed from the team")
)

// colorSlots is how many project colours the dashboard has.
const colorSlots = 7

const dayLayout = "2006-01-02"

// Store is the server's one SQLite file.
type Store struct{ db *sql.DB }

func Open(path string) (*Store, error) {
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	// A project is one or more names: every Mac's spelling points at it through `names`.
	// Totals keep the name they arrived with, so a merge can always be split again.
	_, err = db.Exec(`
		CREATE TABLE IF NOT EXISTS devices (
			id         TEXT PRIMARY KEY,
			machine    TEXT NOT NULL UNIQUE,
			name       TEXT NOT NULL,
			token_hash TEXT NOT NULL,
			revoked    INTEGER NOT NULL DEFAULT 0,
			last_seen  INTEGER NOT NULL DEFAULT 0
		);
		CREATE TABLE IF NOT EXISTS projects (
			id    INTEGER PRIMARY KEY AUTOINCREMENT,
			name  TEXT NOT NULL,
			color INTEGER NOT NULL DEFAULT 0
		);
		CREATE TABLE IF NOT EXISTS names (
			norm       TEXT PRIMARY KEY,
			label      TEXT NOT NULL,
			project_id INTEGER NOT NULL REFERENCES projects(id)
		);
		CREATE TABLE IF NOT EXISTS totals (
			device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
			day       TEXT NOT NULL,
			norm      TEXT NOT NULL REFERENCES names(norm),
			seconds   INTEGER NOT NULL,
			PRIMARY KEY (device_id, day, norm)
		);
		CREATE TABLE IF NOT EXISTS deleted (
			norm    TEXT PRIMARY KEY,
			through TEXT NOT NULL
		);
		CREATE TABLE IF NOT EXISTS meta (
			key   TEXT PRIMARY KEY,
			value TEXT NOT NULL
		);
		CREATE INDEX IF NOT EXISTS totals_day ON totals (day);`)
	if err != nil {
		db.Close()
		return nil, err
	}
	s := &Store{db}
	if err := s.upgrade(); err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}

// upgrade brings a database from an earlier version up to date.
func (s *Store) upgrade() error {
	return s.tx(func(tx *sql.Tx) error {
		var version int
		if err := tx.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil || version >= 3 {
			return err
		}
		// Made once per database. It moves with the data, but a new server gets a new one.
		if _, err := tx.Exec(`INSERT OR IGNORE INTO meta (key, value) VALUES ('instance', ?)`, randomHex(8)); err != nil {
			return err
		}
		// syncs counts what each Mac has sent, so a Mac can tell when the server went back in time.
		if _, err := tx.Exec(`ALTER TABLE devices ADD COLUMN syncs INTEGER NOT NULL DEFAULT 0; PRAGMA user_version = 3`); err != nil || version == 2 {
			return err
		}
		// Columns first: grouping below reads all of them.
		if _, err := tx.Exec(`
			ALTER TABLE projects ADD COLUMN archived INTEGER NOT NULL DEFAULT 0;
			ALTER TABLE names ADD COLUMN ignored INTEGER NOT NULL DEFAULT 0;
			CREATE TABLE ignored (word TEXT PRIMARY KEY COLLATE NOCASE);
			`); err != nil || version == 1 {
			return err
		}
		// named: someone chose the name on the dashboard, so grouping leaves it alone.
		if _, err := tx.Exec(`ALTER TABLE projects ADD COLUMN named INTEGER NOT NULL DEFAULT 0`); err != nil {
			return err
		}
		if _, err := tx.Exec(`UPDATE projects SET named = 1 WHERE name NOT IN (SELECT label FROM names WHERE project_id = projects.id)
			OR (SELECT COUNT(*) FROM names WHERE project_id = projects.id) > 1`); err != nil {
			return err
		}
		return groupExisting(tx)
	})
}

func (s *Store) Close() error { return s.db.Close() }

func (s *Store) tx(fn func(*sql.Tx) error) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}

func hash(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

// normalize makes spellings of one project equal: case, spaces, dashes and underscores don't count.
func normalize(name string) string {
	return strings.Join(strings.FieldsFunc(strings.ToLower(name), func(r rune) bool {
		return unicode.IsSpace(r) || r == '_' || r == '-'
	}), " ")
}

// MARK: Macs

type Device struct {
	ID, Name string
	Revoked  bool
	LastSeen int64
}

// Position names the server's database and says how often this Mac has synced with it. Each
// sync adds one. A Mac that gets another answer than it expects knows that the server's data
// isn't what it was, after a restore from a backup for example, and sends all its days again.
type Position struct {
	Instance string `json:"instance"`
	Syncs    int64  `json:"syncs"`
}

func position(tx *sql.Tx, where, id string) (p Position, err error) {
	err = tx.QueryRow(`SELECT (SELECT value FROM meta WHERE key = 'instance'), syncs FROM devices WHERE `+where+` = ?`, id).
		Scan(&p.Instance, &p.Syncs)
	return p, err
}

// Join registers a Mac, or gives a Mac that joined before a new token. isNew tells the
// Mac that the server has none of its time yet.
func (s *Store) Join(machine, name string) (token string, isNew bool, at Position, err error) {
	token = randomHex(32)
	err = s.tx(func(tx *sql.Tx) error {
		var revoked bool
		err := tx.QueryRow(`SELECT revoked FROM devices WHERE machine = ?`, machine).Scan(&revoked)
		if errors.Is(err, sql.ErrNoRows) {
			isNew = true
			_, err = tx.Exec(`INSERT INTO devices (id, machine, name, token_hash) VALUES (?, ?, ?, ?)`,
				randomHex(4), machine, name, hash(token))
			if err == nil {
				at, err = position(tx, "machine", machine)
			}
			return err
		}
		if err != nil {
			return err
		}
		if revoked {
			return ErrRevoked
		}
		if _, err = tx.Exec(`UPDATE devices SET name = ?, token_hash = ? WHERE machine = ?`, name, hash(token), machine); err != nil {
			return err
		}
		at, err = position(tx, "machine", machine)
		return err
	})
	return token, isNew, at, err
}

func (s *Store) DeviceByToken(token string) (string, error) {
	var id string
	err := s.db.QueryRow(`SELECT id FROM devices WHERE token_hash = ? AND revoked = 0`, hash(token)).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", ErrNotFound
	}
	return id, err
}

func (s *Store) Devices() ([]Device, error) {
	rows, err := s.db.Query(`SELECT id, name, revoked, last_seen FROM devices ORDER BY name`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Device
	for rows.Next() {
		var d Device
		if err := rows.Scan(&d.ID, &d.Name, &d.Revoked, &d.LastSeen); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

func affected(r sql.Result, err error) error {
	if err != nil {
		return err
	}
	if n, _ := r.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

func (s *Store) SetRevoked(id string, revoked bool) error {
	return affected(s.db.Exec(`UPDATE devices SET revoked = ? WHERE id = ?`, revoked, id))
}

// RemoveDevice deletes a Mac and everything it sent.
func (s *Store) RemoveDevice(id string) error {
	return affected(s.db.Exec(`DELETE FROM devices WHERE id = ?`, id))
}

// MARK: Sync

type Entry struct {
	Project string `json:"project"`
	Seconds int64  `json:"seconds"`
}

// PutDays replaces whole days for one Mac. Sending the same thing twice changes nothing,
// and an empty day clears it. Days that aren't mentioned stay as they are.
func (s *Store) PutDays(device, name string, days map[string][]Entry) (at Position, err error) {
	err = s.tx(func(tx *sql.Tx) error {
		// In date order, so new projects get their numbers and colours predictably.
		order := make([]string, 0, len(days))
		for d := range days {
			order = append(order, d)
		}
		sort.Strings(order)
		for _, day := range order {
			if _, err := tx.Exec(`DELETE FROM totals WHERE device_id = ? AND day = ?`, device, day); err != nil {
				return err
			}
			for _, e := range days[day] {
				norm := normalize(e.Project)
				if norm == "" || e.Seconds <= 0 {
					continue
				}
				if gone, err := wasDeleted(tx, norm, day); err != nil {
					return err
				} else if gone {
					continue
				}
				if err := ensureName(tx, norm, strings.TrimSpace(e.Project), day); err != nil {
					return err
				}
				if _, err := tx.Exec(`INSERT INTO totals (device_id, day, norm, seconds) VALUES (?, ?, ?, ?)
					ON CONFLICT DO UPDATE SET seconds = MIN(86400, seconds + excluded.seconds)`, device, day, norm, e.Seconds); err != nil {
					return err
				}
			}
		}
		if _, err := tx.Exec(`UPDATE devices SET name = ?, last_seen = ?, syncs = syncs + 1 WHERE id = ?`, name, time.Now().Unix(), device); err != nil {
			return err
		}
		var err error
		at, err = position(tx, "id", device)
		return err
	})
	return at, err
}

// ensureName finds a home for a name the server hasn't seen: its shoot's project, or a new one.
func ensureName(tx *sql.Tx, norm, label, day string) error {
	var n int
	if err := tx.QueryRow(`SELECT COUNT(*) FROM names WHERE norm = ?`, norm).Scan(&n); err != nil || n > 0 {
		return err
	}
	id, err := findGroup(tx, label, day, 0)
	if err != nil {
		return err
	}
	if id == 0 {
		if id, err = newProject(tx, label); err != nil {
			return err
		}
	}
	words, err := stringsIn(tx, allIgnored)
	if err != nil {
		return err
	}
	if _, err = tx.Exec(`INSERT INTO names (norm, label, project_id, ignored) VALUES (?, ?, ?, ?)`, norm, label, id, hiddenBy(words, label)); err != nil {
		return err
	}
	return nameGroup(tx, id)
}

// newProject takes the colour used least by the most recent projects, and keeps it for good.
func newProject(tx *sql.Tx, name string) (int64, error) {
	used := make([]int, colorSlots)
	rows, err := tx.Query(`SELECT color FROM projects ORDER BY id DESC LIMIT ?`, colorSlots-1)
	if err != nil {
		return 0, err
	}
	for rows.Next() {
		var c int
		if err := rows.Scan(&c); err != nil {
			rows.Close()
			return 0, err
		}
		used[c%colorSlots]++
	}
	rows.Close()
	best := 0
	for i, n := range used {
		if n < used[best] {
			best = i
		}
	}
	r, err := tx.Exec(`INSERT INTO projects (name, color) VALUES (?, ?)`, name, best)
	if err != nil {
		return 0, err
	}
	return r.LastInsertId()
}

// MARK: Tidying up

func (s *Store) Rename(id int64, name string) error {
	return affected(s.db.Exec(`UPDATE projects SET name = ?, named = 1 WHERE id = ?`, name, id))
}

// Merge makes every name of `from` count as `into`.
func (s *Store) Merge(from, into int64) error {
	if from == into {
		return errors.New("pick a different project")
	}
	return s.tx(func(tx *sql.Tx) error { return merge(tx, from, into) })
}

func merge(tx *sql.Tx, from, into int64) error {
	if err := affected(tx.Exec(`UPDATE projects SET named = 1 WHERE id = ?`, into)); err != nil {
		return err
	}
	if err := affected(tx.Exec(`UPDATE names SET project_id = ? WHERE project_id = ?`, into, from)); err != nil {
		return err
	}
	_, err := tx.Exec(`DELETE FROM projects WHERE id = ?`, from)
	return err
}

// Split gives one of a project's names a project of its own again.
func (s *Store) Split(id int64, norm string) (int64, error) {
	var created int64
	err := s.tx(func(tx *sql.Tx) error {
		var label string
		err := tx.QueryRow(`SELECT label FROM names WHERE project_id = ? AND norm = ?`, id, norm).Scan(&label)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		if err != nil {
			return err
		}
		var n int
		if err := tx.QueryRow(`SELECT COUNT(*) FROM names WHERE project_id = ?`, id).Scan(&n); err != nil {
			return err
		}
		if n < 2 {
			return errors.New("this project has only one name")
		}
		if created, err = newProject(tx, label); err != nil {
			return err
		}
		if _, err = tx.Exec(`UPDATE names SET project_id = ? WHERE norm = ?`, created, norm); err != nil {
			return err
		}
		return nameGroup(tx, id)
	})
	return created, err
}

// MARK: Reading. Nothing below returns time per person: people are only ever a list of names.

type Project struct {
	ID      int64  `json:"id"`
	Name    string `json:"name"`
	Color   int    `json:"color"`
	Seconds int64  `json:"seconds"` // in the period
	AllTime int64  `json:"allTime"`
	Started string `json:"started"` // first day ever
	Last    string `json:"last"`    // last day ever
	Videos  int    `json:"videos"`  // names grouped under it

	Archived bool     `json:"archived"`
	People   []string `json:"people"` // who worked on it in the period, alphabetically
}

type LogEntry struct {
	Day     string `json:"day"`
	Project int64  `json:"project"`
	Name    string `json:"name"`
	Seconds int64  `json:"seconds"`
}

// Projects lists the projects worked on between two days (inclusive), most time first.
func (s *Store) Projects(from, to string) ([]Project, error) { return s.projects(from, to, false) }

// Archived lists the projects that were put away.
func (s *Store) Archived() ([]Project, error) { return s.projects("2000-01-01", "2099-12-31", true) }

func (s *Store) projects(from, to string, archived bool) ([]Project, error) {
	rows, err := s.db.Query(`
		SELECT p.id, p.name, p.color, SUM(CASE WHEN t.day BETWEEN ?1 AND ?2 THEN t.seconds ELSE 0 END) AS secs,
		       SUM(t.seconds), MIN(t.day), MAX(t.day), COUNT(DISTINCT t.norm)
		FROM totals t JOIN names n ON n.norm = t.norm JOIN projects p ON p.id = n.project_id
		WHERE n.ignored = 0 AND p.archived = ?3
		GROUP BY p.id HAVING secs > 0 ORDER BY secs DESC, p.name`, from, to, archived)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Project{}
	for rows.Next() {
		p := Project{Archived: archived}
		if err := rows.Scan(&p.ID, &p.Name, &p.Color, &p.Seconds, &p.AllTime, &p.Started, &p.Last, &p.Videos); err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	rows.Close() // the one connection is needed again
	for i := range out {
		if out[i].People, err = s.People(out[i].ID, from, to); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// Log is the daily project log, newest day first. project 0 means all that aren't archived.
func (s *Store) Log(from, to string, project int64) ([]LogEntry, error) {
	rows, err := s.db.Query(`
		SELECT t.day, p.id, p.name, SUM(t.seconds) AS secs
		FROM totals t JOIN names n ON n.norm = t.norm JOIN projects p ON p.id = n.project_id
		WHERE t.day BETWEEN ?1 AND ?2 AND n.ignored = 0 AND (?3 = 0 AND p.archived = 0 OR p.id = ?3)
		GROUP BY t.day, p.id ORDER BY t.day DESC, secs DESC, p.name`, from, to, project)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []LogEntry{}
	for rows.Next() {
		var e LogEntry
		if err := rows.Scan(&e.Day, &e.Project, &e.Name, &e.Seconds); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

type Name struct {
	Norm    string `json:"key"`
	Label   string `json:"label"`
	Seconds int64  `json:"seconds"` // in the period
}

type Detail struct {
	Project
	Names []Name `json:"names"`
}

type querier interface {
	Query(query string, args ...any) (*sql.Rows, error)
}

func stringsIn(q querier, query string, args ...any) ([]string, error) {
	rows, err := q.Query(query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []string{}
	for rows.Next() {
		var v string
		if err := rows.Scan(&v); err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, rows.Err()
}

// People are the names of who worked on a project in a period, alphabetically.
func (s *Store) People(id int64, from, to string) ([]string, error) {
	return stringsIn(s.db, `SELECT DISTINCT d.name FROM totals t JOIN names n ON n.norm = t.norm JOIN devices d ON d.id = t.device_id
		WHERE n.project_id = ? AND n.ignored = 0 AND t.day BETWEEN ? AND ? ORDER BY d.name COLLATE NOCASE`, id, from, to)
}

func (s *Store) Project(id int64, from, to string) (*Detail, error) {
	d := &Detail{Names: []Name{}}
	err := s.db.QueryRow(`
		SELECT p.id, p.name, p.color, COALESCE(SUM(CASE WHEN t.day BETWEEN ?2 AND ?3 THEN t.seconds END), 0),
		       COALESCE(SUM(t.seconds), 0), COALESCE(MIN(t.day), ''), COALESCE(MAX(t.day), ''), p.archived
		FROM projects p JOIN names n ON n.project_id = p.id LEFT JOIN totals t ON t.norm = n.norm
		WHERE p.id = ?1 AND n.ignored = 0 GROUP BY p.id`, id, from, to).
		Scan(&d.ID, &d.Name, &d.Color, &d.Seconds, &d.AllTime, &d.Started, &d.Last, &d.Archived)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if d.People, err = s.People(id, from, to); err != nil {
		return nil, err
	}
	rows, err := s.db.Query(`SELECT n.norm, n.label, COALESCE(SUM(CASE WHEN t.day BETWEEN ?2 AND ?3 THEN t.seconds END), 0) AS secs
		FROM names n LEFT JOIN totals t ON t.norm = n.norm WHERE n.project_id = ?1 AND n.ignored = 0
		GROUP BY n.norm ORDER BY secs DESC, n.label COLLATE NOCASE`, id, from, to)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var n Name
		if err := rows.Scan(&n.Norm, &n.Label, &n.Seconds); err != nil {
			return nil, err
		}
		d.Names = append(d.Names, n)
	}
	d.Videos = len(d.Names)
	return d, rows.Err()
}
