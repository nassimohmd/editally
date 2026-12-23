package team

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

var cfg = Config{TeamKey: "team-key-0123456789abcdef", Passcode: "letmein", AIKey: "ai-key-0123456789abcdefgh"}

type env struct {
	t         *testing.T
	store     *Store
	sync, web *httptest.Server
	browser   *http.Client
}

func setup(t *testing.T) *env {
	t.Helper()
	s, err := Open(filepath.Join(t.TempDir(), "team.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	jar, _ := cookiejar.New(nil)
	e := &env{t, s, httptest.NewServer(SyncHandler(s, cfg)), httptest.NewServer(WebHandler(s, cfg, make([]byte, 32))), &http.Client{Jar: jar}}
	t.Cleanup(func() { e.sync.Close(); e.web.Close(); s.Close() })
	return e
}

func jsonBody(v any) io.Reader {
	b, _ := json.Marshal(v)
	return bytes.NewReader(b)
}

// do sends a request, checks its status and returns the body.
func (e *env) do(c *http.Client, method, url, token string, body any, want int) string {
	e.t.Helper()
	b, _ := json.Marshal(body)
	r, _ := http.NewRequest(method, url, bytes.NewReader(b))
	r.Header.Set("Content-Type", "application/json")
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	res, err := c.Do(r)
	if err != nil {
		e.t.Fatal(err)
	}
	defer res.Body.Close()
	out, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		e.t.Fatalf("%s %s: got %d, want %d: %s", method, url, res.StatusCode, want, out)
	}
	return string(out)
}

func (e *env) join(machine, name string) string {
	e.t.Helper()
	var r struct{ Token string }
	json.Unmarshal([]byte(e.do(http.DefaultClient, "POST", e.sync.URL+"/api/sync/join", "",
		map[string]string{"teamKey": cfg.TeamKey, "machine": machine + strings.Repeat("0", 16), "name": name}, 200)), &r)
	return r.Token
}

func (e *env) push(token, name string, days map[string][]Entry, want int) {
	e.t.Helper()
	e.do(http.DefaultClient, "PUT", e.sync.URL+"/api/sync/days", token, map[string]any{"name": name, "days": days}, want)
}

func (e *env) unlock() {
	e.t.Helper()
	e.do(e.browser, "POST", e.web.URL+"/api/unlock", "", map[string]string{"passcode": cfg.Passcode}, 200)
}

func (e *env) projects() map[string]Project {
	e.t.Helper()
	list, err := e.store.Projects("2000-01-01", "2099-12-31")
	if err != nil {
		e.t.Fatal(err)
	}
	m := map[string]Project{}
	for _, p := range list {
		m[p.Name] = p
	}
	return m
}

func (e *env) seconds(name string, want int64) {
	e.t.Helper()
	if got := e.projects()[name].Seconds; got != want {
		e.t.Fatalf("%s: got %d s, want %d s", name, got, want)
	}
}

func TestSyncAddsUpAcrossMacs(t *testing.T) {
	e := setup(t)
	a, b := e.join("a", "Lina"), e.join("b", "Omar")
	e.push(a, "Lina", map[string][]Entry{"2026-12-17": {{"Hotel Launch", 3600}, {"Showreel", 600}}}, 200)
	e.push(b, "Omar", map[string][]Entry{"2026-12-17": {{"HOTEL_LAUNCH", 1800}}}, 200)
	e.seconds("Hotel Launch", 5400)
	// The same again changes nothing; a day is replaced, and an empty day is cleared.
	e.push(b, "Omar", map[string][]Entry{"2026-12-17": {{"HOTEL_LAUNCH", 1800}}}, 200)
	e.seconds("Hotel Launch", 5400)
	e.push(b, "Omar", map[string][]Entry{"2026-12-17": {}}, 200)
	e.seconds("Hotel Launch", 3600)
	// Two spellings on one Mac add up.
	e.push(b, "Omar", map[string][]Entry{"2026-12-16": {{"hotel launch", 60}, {"Hotel-Launch", 40}}}, 200)
	e.seconds("Hotel Launch", 3700)
	// Joining again keeps the time and replaces the token.
	b2 := e.join("b", "Omar")
	e.push(b, "Omar", nil, 401)
	e.push(b2, "Omar", nil, 200)
	e.seconds("Hotel Launch", 3700)
	// Leaving takes the time away.
	e.do(http.DefaultClient, "DELETE", e.sync.URL+"/api/sync/device", b2, nil, 200)
	e.seconds("Hotel Launch", 3600)
}

func TestSyncRefusesBadInput(t *testing.T) {
	e := setup(t)
	tok := e.join("a", "Lina")
	e.push("", "x", nil, 401)
	e.push("nope", "x", nil, 401)
	e.push(tok, "Lina", map[string][]Entry{"yesterday": {}}, 400)
	e.push(tok, "Lina", map[string][]Entry{"2026-12-17": {{"A", 999999}}}, 400)
	devices, _ := e.store.Devices()
	if err := e.store.SetRevoked(devices[0].ID, true); err != nil {
		t.Fatal(err)
	}
	e.push(tok, "Lina", nil, 401)
	join := func(key string, want int) {
		e.do(http.DefaultClient, "POST", e.sync.URL+"/api/sync/join", "", map[string]string{"teamKey": key, "machine": "a" + strings.Repeat("0", 16), "name": "Lina"}, want)
	}
	join(cfg.TeamKey, 403) // revoked
	for range maxFailures {
		join("wrong", 403)
	}
	join(cfg.TeamKey, 429)
}

func TestMergeAndSplit(t *testing.T) {
	e := setup(t)
	tok := e.join("a", "Lina")
	day := map[string][]Entry{"2026-12-17": {{"Hotel", 100}, {"Resort", 50}}}
	e.push(tok, "Lina", day, 200)
	p := e.projects()
	if p["Hotel"].Color == p["Resort"].Color {
		t.Fatal("new projects should get different colours")
	}
	if err := e.store.Merge(p["Resort"].ID, p["Hotel"].ID); err != nil {
		t.Fatal(err)
	}
	e.seconds("Hotel", 150)
	e.push(tok, "Lina", day, 200) // later syncs follow the merge
	e.seconds("Hotel", 150)
	if _, err := e.store.Split(p["Hotel"].ID, "resort"); err != nil {
		t.Fatal(err)
	}
	e.seconds("Hotel", 100)
	e.seconds("Resort", 50)
	if err := e.store.Rename(p["Hotel"].ID, "Hotel film"); err != nil {
		t.Fatal(err)
	}
	e.push(tok, "Lina", day, 200)
	e.seconds("Hotel film", 100)
}

func TestDashboardNeedsPasscode(t *testing.T) {
	e := setup(t)
	for _, path := range []string{"/api/summary", "/api/projects/1", "/api/log.csv"} {
		e.do(e.browser, "GET", e.web.URL+path, "", nil, 401)
	}
	e.do(e.browser, "POST", e.web.URL+"/api/projects/1/rename", "", map[string]string{"name": "x"}, 401)
	// The sync API isn't on the published port, and the dashboard isn't on the sync port.
	e.do(e.browser, "POST", e.web.URL+"/api/sync/join", "", nil, 405)
	e.do(e.browser, "GET", e.sync.URL+"/api/summary", "", nil, 404)
	e.do(e.browser, "POST", e.web.URL+"/api/unlock", "", map[string]string{"passcode": "wrong"}, 403)
	e.unlock()
	e.do(e.browser, "GET", e.web.URL+"/api/summary?from=2026-12-01&to=2026-12-31", "", nil, 200)
	e.do(e.browser, "GET", e.web.URL+"/api/summary?from=2026-12-31&to=2026-12-01", "", nil, 400)
	e.do(e.browser, "GET", e.web.URL+"/api/projects/99", "", nil, 404)
	// Other websites can only send forms, which are refused.
	r, _ := e.browser.Post(e.web.URL+"/api/projects/1/rename", "text/plain", strings.NewReader(`{"name":"x"}`))
	if r.StatusCode != http.StatusUnsupportedMediaType {
		t.Fatal("plain text should be refused:", r.StatusCode)
	}
	for range maxFailures - 1 { // one was wrong above
		e.do(http.DefaultClient, "POST", e.web.URL+"/api/unlock", "", map[string]string{"passcode": "wrong"}, 403)
	}
	e.do(http.DefaultClient, "POST", e.web.URL+"/api/unlock", "", map[string]string{"passcode": cfg.Passcode}, 429)
}

// Nothing the dashboard or an AI can read may tie a person to an amount of time.
func TestNoTimePerPerson(t *testing.T) {
	e := setup(t)
	e.push(e.join("a", "Lina"), "Lina", map[string][]Entry{"2026-12-17": {{"Hotel", 3600}}}, 200)
	e.push(e.join("b", "Omar"), "Omar", map[string][]Entry{"2026-12-17": {{"Hotel", 1800}}}, 200)
	e.unlock()
	key := "?from=2026-12-01&to=2026-12-31&key=" + cfg.AIKey
	for _, path := range []string{"/api/log.csv", "/api/ai/summary" + key, "/api/ai/log" + key} {
		if out := e.do(e.browser, "GET", e.web.URL+path, "", nil, 200); strings.Contains(out, "Lina") || strings.Contains(out, "Omar") {
			t.Fatalf("%s names people: %s", path, out)
		}
	}
	// Projects list who worked on them, and that is all.
	for _, path := range []string{"/api/projects/1", "/api/summary"} {
		out := e.do(e.browser, "GET", e.web.URL+path, "", nil, 200)
		if !strings.Contains(out, `"people":["Lina","Omar"]`) || strings.Contains(out, "3600") || strings.Contains(out, "1800") {
			t.Fatal(out)
		}
		if _, log, ok := strings.Cut(out, `"log":[`); !ok || strings.Contains(log[:strings.Index(log, "]")], "Lina") {
			t.Fatal(out)
		}
	}
}

func TestAI(t *testing.T) {
	e := setup(t)
	e.push(e.join("a", "Lina"), "Lina", map[string][]Entry{"2026-12-14": {{"Hotel", 5400}}, "2026-12-07": {{"Rally", 1800}}}, 200)
	e.do(http.DefaultClient, "GET", e.web.URL+"/api/ai/summary", "", nil, 401)
	e.do(http.DefaultClient, "POST", e.web.URL+"/mcp/wrong", "", nil, 401)
	e.do(http.DefaultClient, "GET", e.web.URL+"/api/ai/projects", cfg.AIKey, nil, 200)

	c := mcp.NewClient(&mcp.Implementation{Name: "test", Version: "1"}, nil)
	session, err := c.Connect(context.Background(), &mcp.StreamableClientTransport{Endpoint: e.web.URL + "/mcp/" + cfg.AIKey, DisableStandaloneSSE: true}, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	call := func(name string, args map[string]any) string {
		t.Helper()
		res, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: name, Arguments: args})
		if err != nil {
			t.Fatal(err)
		}
		b, _ := json.Marshal(res.StructuredContent)
		if res.IsError {
			t.Fatalf("%s: %v", name, res.Content[0])
		}
		return string(b)
	}
	dates := map[string]any{"from": "2026-12-01", "to": "2026-12-31"}
	if out := call("time_summary", dates); !strings.Contains(out, `"total_hours":2`) || !strings.Contains(out, `"percent":75`) {
		t.Fatal(out)
	}
	dates["group_by"] = "week"
	if out := call("time_summary", dates); !strings.Contains(out, "2026-12-14 to 2026-12-20") {
		t.Fatal(out)
	}
	if out := call("list_projects", map[string]any{"name_contains": "hot"}); !strings.Contains(out, `"people":["Lina"]`) || strings.Contains(out, "Rally") {
		t.Fatal(out)
	}
	if out := call("read_log", map[string]any{"from": "2026-12-01", "to": "2026-12-31", "project": "rally"}); !strings.Contains(out, `"hours":0.5`) || strings.Contains(out, "Hotel") {
		t.Fatal(out)
	}
}

func TestCloseness(t *testing.T) {
	for _, c := range []struct {
		a, b string
		days int
	}{
		{"F1 Thursday", "F1 second", sureDays},
		{"F1 EP2", "F1 Launch shorts", sureDays},
		{"Mina Cup ITG 5", "Minacup wrapup", sureDays},
		{"Enrich me awards", "EnrichMe slideshow", sureDays},
		{"Football Escapes 2026 October", "football escape free style", sureDays},
		{"Marina", "Marina backup mac", sureDays},
		{"Imagination", "Imagination (Copy)", sureDays},
		{"Diego first", "Diego second cut", looseDays},
		{"THE PIT TALK LOGO", "Pittalk EP1", sureDays},
		{"Interviews", "Interviews Hotel", 0},
		{"HBD Correa", "HBD Lamela", 0},
		{"Birthday Reel A", "Birthday Reel B", 0},
		{"Dubai Mall", "Dubai Marathon", 0},
		{"New Project 1", "New Project 2", 0},
		{"Football day", "Football Escape", 0},
		{"Photoshop", "Photoshop poster", 0},
		{"Farah", "Farahnaz", 0},
		{"Hotel Launch", "Desert Rally", 0},
		{"", "2026", 0},
	} {
		for _, p := range [][2]string{{c.a, c.b}, {c.b, c.a}} {
			if got, _ := closeness(p[0], p[1]); got != c.days {
				t.Errorf("%q and %q: got %d days, want %d", p[0], p[1], got, c.days)
			}
		}
	}
}

func TestGroupName(t *testing.T) {
	for want, labels := range map[string][]string{
		"F1":           {"F1 Thursday", "F1 second"},
		"Real Betis":   {"Real Betis vs Sevilla", "Real Betis vs Villarreal"},
		"PIT TALK":     {"THE PIT TALK LOGO", "Pittalk EP1"},
		"Mina Cup ITG": {"Mina Cup ITG 5", "Mina Cup ITG EP4"},
		"The Hotel":    {"The Hotel"},
		"":             {"Hotel", "Rally"},
	} {
		if got := groupName(labels); got != want {
			t.Errorf("%q: got %q, want %q", labels, got, want)
		}
	}
}

func TestGroupsVideosOfOneShoot(t *testing.T) {
	e := setup(t)
	a, b := e.join("a", "Lina"), e.join("b", "Omar")
	e.push(a, "Lina", map[string][]Entry{"2026-12-14": {{"F1 Thursday", 100}, {"Hotel", 10}}, "2026-06-01": {{"F1 June", 7}}}, 200)
	e.push(b, "Omar", map[string][]Entry{"2026-12-17": {{"F1 second", 50}}}, 200)
	p := e.projects()
	if len(p) != 3 || p["F1"].Seconds != 150 || p["F1"].Videos != 2 || p["F1 June"].Seconds != 7 {
		t.Fatalf("%+v", p)
	}
	// A split sticks, also when the same names come in again.
	if _, err := e.store.Split(p["F1"].ID, "f1 second"); err != nil {
		t.Fatal(err)
	}
	e.push(b, "Omar", map[string][]Entry{"2026-12-17": {{"F1 second", 60}}}, 200)
	e.seconds("F1 Thursday", 100)
	e.seconds("F1 second", 60)
	// So does a name chosen by hand.
	if err := e.store.Rename(p["F1"].ID, "Grand Prix"); err != nil {
		t.Fatal(err)
	}
	e.push(a, "Lina", map[string][]Entry{"2026-12-15": {{"F1 Thursday v2", 5}}}, 200)
	e.seconds("Grand Prix", 105)
	// The next shoot with several videos gets its month.
	e.push(a, "Lina", map[string][]Entry{"2027-03-01": {{"BGP one", 1}, {"BGP two", 1}}, "2027-08-01": {{"BGP three", 3}, {"BGP four", 3}}}, 200)
	e.seconds("BGP", 2)
	e.seconds("BGP (Aug 2027)", 6)
}

func TestUpgradeGroupsExisting(t *testing.T) {
	path := filepath.Join(t.TempDir(), "old.sqlite")
	s, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	// As the first version left it.
	if _, err := s.db.Exec(`ALTER TABLE projects DROP COLUMN named; ` + undoTidy + ` PRAGMA user_version = 0;
		INSERT INTO devices (id, machine, name, token_hash) VALUES ('d', 'm', 'Lina', 'h');
		INSERT INTO projects (id, name) VALUES (1, 'F1 second'), (2, 'F1 Thursday'), (3, 'Hotel'), (4, 'My name for it');
		INSERT INTO names (norm, label, project_id) VALUES ('f1 second', 'F1 second', 1), ('f1 thursday', 'F1 Thursday', 2), ('hotel', 'Hotel', 3), ('hotel x', 'Hotel x', 4);
		INSERT INTO totals (device_id, day, norm, seconds) VALUES ('d', '2026-12-17', 'f1 second', 5), ('d', '2026-12-18', 'f1 thursday', 6), ('d', '2026-12-18', 'hotel', 7), ('d', '2026-12-18', 'hotel x', 8);`); err != nil {
		t.Fatal(err)
	}
	s.Close()
	for range 2 { // the second time changes nothing
		if s, err = Open(path); err != nil {
			t.Fatal(err)
		}
		list, _ := s.Projects("2000-01-01", "2099-12-31")
		if len(list) != 2 || list[0].Name != "My name for it" || list[0].Seconds != 15 || list[1].Name != "F1" || list[1].Seconds != 11 {
			t.Fatalf("%+v", list)
		}
		s.Close()
	}
}

// A Mac can tell from the instance ID and the count of its syncs that the server's data isn't
// what it was.
func TestInstanceAndSyncCount(t *testing.T) {
	type reply struct {
		Token, Instance string
		Syncs           int64
	}
	e := setup(t)
	call := func(method, path, token string, body any) (r reply) {
		t.Helper()
		if err := json.Unmarshal([]byte(e.do(http.DefaultClient, method, e.sync.URL+path, token, body, 200)), &r); err != nil {
			t.Fatal(err)
		}
		return r
	}
	who := map[string]string{"teamKey": cfg.TeamKey, "machine": "a" + strings.Repeat("0", 16), "name": "Lina"}
	joined := call("POST", "/api/sync/join", "", who)
	if len(joined.Instance) != 16 || joined.Syncs != 0 {
		t.Fatalf("%+v", joined)
	}
	put := func() reply {
		return call("PUT", "/api/sync/days", joined.Token, map[string]any{"name": "Lina", "days": map[string][]Entry{"2026-12-17": {{"Hotel", 60}}}})
	}
	if r := put(); r.Syncs != 1 || r.Instance != joined.Instance {
		t.Fatalf("%+v", r)
	}

	// Tonight's backup, more work, and then the backup is put back.
	copied := filepath.Join(t.TempDir(), "team.sqlite")
	if _, err := e.store.db.Exec(`VACUUM INTO ?`, copied); err != nil {
		t.Fatal(err)
	}
	put()
	if r := put(); r.Syncs != 3 {
		t.Fatalf("%+v", r)
	}
	restored, err := Open(copied)
	if err != nil {
		t.Fatal(err)
	}
	defer restored.Close()
	srv := httptest.NewServer(SyncHandler(restored, cfg))
	defer srv.Close()
	e.sync.Close()
	e.sync = srv
	if r := put(); r.Syncs != 2 || r.Instance != joined.Instance { // the Mac expects 4
		t.Fatalf("a restored server should be the same one, but behind: %+v", r)
	}
	// Joining again keeps the count.
	if r := call("POST", "/api/sync/join", "", who); r.Syncs != 2 || r.Instance != joined.Instance {
		t.Fatalf("%+v", r)
	}

	// Another server has another ID.
	if other := setup(t); other.instance() == joined.Instance {
		t.Fatal("two servers with one instance ID")
	}
}

func (e *env) instance() (id string) {
	e.t.Helper()
	if err := e.store.db.QueryRow(`SELECT value FROM meta WHERE key = 'instance'`).Scan(&id); err != nil {
		e.t.Fatal(err)
	}
	return id
}
