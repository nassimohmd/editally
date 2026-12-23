package team

import (
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func (e *env) post(path string, body any, want int) string {
	e.t.Helper()
	return e.do(e.browser, "POST", e.web.URL+path, "", body, want)
}

func (e *env) get(path string) string {
	e.t.Helper()
	return e.do(e.browser, "GET", e.web.URL+path, "", nil, 200)
}

func (e *env) gone(name string) {
	e.t.Helper()
	if _, ok := e.projects()[name]; ok {
		e.t.Fatalf("%s should not be listed", name)
	}
}

func TestArchive(t *testing.T) {
	e := setup(t)
	mac := e.join("a", "Ana")
	e.push(mac, "Ana", map[string][]Entry{"2026-03-02": {{"Harbour Film", 3600}, {"Kite Brand", 600}}}, 200)
	e.unlock()
	id := e.projects()["Harbour Film"].ID
	e.post("/api/projects/archive", map[string]any{"ids": []int64{id}, "archived": true}, 200)
	e.gone("Harbour Film")
	for _, path := range []string{"/api/summary", "/api/log.csv", "/api/ai/projects?key=" + cfg.AIKey, "/api/ai/summary?from=2026-03-01&key=" + cfg.AIKey} {
		if out := e.get(path); strings.Contains(out, "Harbour") || !strings.Contains(out, "Kite") {
			t.Fatalf("%s: %s", path, out)
		}
	}
	// Its own time still arrives, quietly; a new video of the same shoot must not vanish with it.
	e.push(mac, "Ana", map[string][]Entry{"2026-03-03": {{"Harbour Film", 60}, {"Harbour Film teaser", 120}}}, 200)
	e.gone("Harbour Film")
	e.seconds("Harbour Film teaser", 120)
	if out := e.get("/api/archived"); !strings.Contains(out, `"seconds":3660`) {
		t.Fatal(out)
	}
	e.post("/api/projects/archive", map[string]any{"ids": []int64{id}, "archived": false}, 200)
	e.seconds("Harbour Film", 3660)
	e.post("/api/projects/archive", map[string]any{"ids": []int64{id, 999}, "archived": true}, 404)
	e.seconds("Harbour Film", 3660) // all or nothing
}

func TestDelete(t *testing.T) {
	e := setup(t)
	ana, ben := e.join("a", "Ana"), e.join("b", "Ben")
	today := time.Now().Format(dayLayout)
	tomorrow := time.Now().AddDate(0, 0, 1).Format(dayLayout)
	later := time.Now().AddDate(0, 0, 2).Format(dayLayout)
	old := map[string][]Entry{"2026-03-02": {{"Harbour one", 100}, {"Harbour two", 200}, {"Kite", 300}}, today: {{"Lantern", 50}}, tomorrow: {{"Mosaic", 60}}}
	e.push(ana, "Ana", old, 200)
	e.push(ben, "Ben", map[string][]Entry{"2026-03-02": {{"Harbour two", 40}}}, 200)
	e.unlock()
	p := e.projects()
	if h := p["Harbour"]; h.AllTime != 340 || strings.Join(h.People, " ") != "Ana Ben" {
		t.Fatalf("%+v", h)
	}
	e.post("/api/projects/delete", map[string]any{"ids": []int64{p["Harbour"].ID, 999}, "confirm": "delete 2"}, 404)
	e.seconds("Harbour", 340) // all or nothing
	// Deleting takes a second step, which has to say how many are going.
	three := []int64{p["Harbour"].ID, p["Lantern"].ID, p["Mosaic"].ID}
	for _, confirm := range []string{"", "yes", "delete", "delete 2"} {
		e.post("/api/projects/delete", map[string]any{"ids": three, "confirm": confirm}, 400)
	}
	e.post("/api/projects/delete", map[string]any{"ids": three[:1]}, 400)
	e.seconds("Harbour", 340)
	e.post("/api/projects/delete", map[string]any{"ids": three, "confirm": " Delete 3 "}, 200)
	// Sending the same days again, or joining later with them, doesn't bring it back.
	e.push(ana, "Ana", old, 200)
	e.push(e.join("c", "Cy"), "Cy", old, 200)
	if list := e.projects(); len(list) != 1 || list["Kite"].Seconds != 600 {
		t.Fatalf("%+v", list)
	}
	// New work does, with only the new time.
	e.push(ana, "Ana", map[string][]Entry{later: {{"Harbour one", 7}, {"Mosaic", 8}}}, 200)
	e.seconds("Harbour one", 7)
	e.seconds("Mosaic", 8)
}

func TestPeopleInPeriod(t *testing.T) {
	e := setup(t)
	e.push(e.join("a", "Ana"), "Ana", map[string][]Entry{"2026-03-02": {{"Kite", 10}}}, 200)
	e.push(e.join("b", "Ben"), "Ben", map[string][]Entry{"2026-03-09": {{"Kite", 10}}}, 200)
	e.push(e.join("c", "Ben"), "Ben", map[string][]Entry{"2026-03-09": {{"Kite", 10}}}, 200) // his other Mac
	e.unlock()
	if out := e.get("/api/summary?from=2026-03-09&to=2026-03-09"); !strings.Contains(out, `"people":["Ben"]`) {
		t.Fatal(out)
	}
	if out := e.get("/api/summary"); !strings.Contains(out, `"people":["Ana","Ben"]`) {
		t.Fatal(out)
	}
}

func TestIgnoredWords(t *testing.T) {
	e := setup(t)
	mac := e.join("a", "Ana")
	e.push(mac, "Ana", map[string][]Entry{"2026-03-02": {{"Focus Adjust", 500}, {"Contest", 600}, {"Kite Brand", 100}}}, 200)
	e.unlock()
	e.post("/api/ignored", map[string]any{"word": "test", "ignored": true}, 200)
	e.post("/api/ignored", map[string]any{"word": "FOCUS-adjust", "ignored": true}, 200)
	e.gone("Focus Adjust")
	e.seconds("Contest", 600) // whole words only
	e.push(mac, "Ana", map[string][]Entry{"2026-03-03": {{"kite_test_2", 50}}}, 200)
	e.seconds("Kite Brand", 100)
	if out := e.get("/api/summary"); strings.Contains(out, "test_2") || strings.Contains(out, "Focus") {
		t.Fatal(out)
	}
	if out := e.get("/api/ignored"); !strings.Contains(out, `"hides":["Focus Adjust"]`) || !strings.Contains(out, `"hides":["kite_test_2"]`) {
		t.Fatal(out)
	}
	e.post("/api/ignored", map[string]any{"word": "focus-ADJUST", "ignored": false}, 200)
	e.seconds("Focus Adjust", 500)
	for _, w := range []string{"", " - ", "a"} {
		e.post("/api/ignored", map[string]any{"word": w, "ignored": true}, 400)
	}
}

func TestMergeSeveral(t *testing.T) {
	e := setup(t)
	mac := e.join("a", "Ana")
	e.push(mac, "Ana", map[string][]Entry{"2026-03-02": {{"Harbour", 100}, {"Kite", 200}, {"Lantern", 300}, {"Mosaic", 400}}}, 200)
	e.unlock()
	p := e.projects()
	ids := []int64{p["Harbour"].ID, p["Kite"].ID, p["Lantern"].ID}
	e.post("/api/projects/merge", map[string]any{"ids": append(ids, 999), "into": ids[2]}, 404)
	e.seconds("Harbour", 100) // nothing half done
	e.post("/api/projects/merge", map[string]any{"ids": ids, "into": ids[2], "name": "Spring shoot"}, 200)
	e.seconds("Spring shoot", 600)
	e.seconds("Mosaic", 400)
	if n := len(e.projects()); n != 2 {
		t.Fatalf("%d projects", n)
	}
}

func TestMacs(t *testing.T) {
	e := setup(t)
	e.push(e.join("a", "Ana"), "Ana", nil, 200)
	e.push(e.join("b", "Ben"), "Ben", nil, 200)
	e.join("c", "Cy") // joined, but nothing ever arrived
	e.unlock()
	want := `{"macs":[{"name":"Ana","syncing":true},{"name":"Ben","syncing":true},{"name":"Cy","syncing":false}]}`
	if out := strings.TrimSpace(e.get("/api/macs")); out != want {
		t.Fatal(out)
	}
	for hours, ok := range map[int]bool{64: true, 80: false} { // a weekend asleep is fine
		macs, _ := e.store.Macs(time.Now().Add(time.Duration(hours) * time.Hour))
		if macs[0].Syncing != ok {
			t.Fatalf("after %d hours: %v", hours, macs[0].Syncing)
		}
	}
}

func TestTidyNeedsPasscode(t *testing.T) {
	e := setup(t)
	for _, p := range []string{"/api/archived", "/api/ignored", "/api/macs"} {
		e.do(e.browser, "GET", e.web.URL+p, "", nil, 401)
	}
	for _, p := range []string{"/api/projects/merge", "/api/projects/archive", "/api/projects/delete", "/api/ignored"} {
		e.post(p, map[string]any{}, 401)
	}
}

const undoTidy = `ALTER TABLE projects DROP COLUMN archived; ALTER TABLE names DROP COLUMN ignored; DROP TABLE ignored; ALTER TABLE devices DROP COLUMN syncs; DROP TABLE meta;`

func TestUpgradeKeepsChoices(t *testing.T) {
	path := filepath.Join(t.TempDir(), "v1.sqlite")
	s, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	// Split by hand in version 1: upgrading must not group them again.
	if _, err := s.db.Exec(undoTidy + ` PRAGMA user_version = 1;
		INSERT INTO devices (id, machine, name, token_hash) VALUES ('d', 'm', 'Ana', 'h');
		INSERT INTO projects (id, name, named) VALUES (1, 'F1 second', 0), (2, 'F1 Thursday', 0);
		INSERT INTO names (norm, label, project_id) VALUES ('f1 second', 'F1 second', 1), ('f1 thursday', 'F1 Thursday', 2);
		INSERT INTO totals (device_id, day, norm, seconds) VALUES ('d', '2026-12-17', 'f1 second', 5), ('d', '2026-12-18', 'f1 thursday', 6);`); err != nil {
		t.Fatal(err)
	}
	s.Close()
	if s, err = Open(path); err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if list, _ := s.Projects("2000-01-01", "2099-12-31"); len(list) != 2 {
		t.Fatalf("%+v", list)
	}
}
