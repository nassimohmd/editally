package team

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/csv"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

//go:embed web
var webFiles embed.FS

const (
	cookieName    = "trimtime"
	cookieDays    = 180
	maxFailures   = 10
	failureWindow = 15 * time.Minute
	minKeyLen     = 24
	minPasscode   = 6
	maxName       = 200
)

// Config comes from the environment (see .env.example).
type Config struct {
	TeamKey  string // Macs join with this
	Passcode string // opens the dashboard
	AIKey    string // opens the AI connector; empty turns it off

	// TrustedProxy is the host name of the Tailscale container that publishes the dashboard.
	// Only its word is taken for where a visitor comes from (see limit.go).
	TrustedProxy string
}

func (c Config) Check() error {
	switch {
	case len(c.TeamKey) < minKeyLen:
		return fmt.Errorf("TEAM_KEY must be at least %d characters", minKeyLen)
	case utf8.RuneCountInString(c.Passcode) < minPasscode:
		return fmt.Errorf("DASHBOARD_PASSCODE must be at least %d characters", minPasscode)
	case c.AIKey != "" && len(c.AIKey) < minKeyLen:
		return fmt.Errorf("AI_KEY must be at least %d characters", minKeyLen)
	case c.AIKey != "" && (c.AIKey == c.TeamKey || c.AIKey == c.Passcode):
		return errors.New("AI_KEY must differ from the other keys")
	}
	return nil
}

func same(a, b string) bool { return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1 }

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func failWith(w http.ResponseWriter, err error) {
	if errors.Is(err, ErrNotFound) {
		fail(w, http.StatusNotFound, "That project no longer exists.")
		return
	}
	log.Println("error:", err)
	fail(w, http.StatusInternalServerError, "Something went wrong on the server.")
}

// readJSON insists on a JSON content type, which other websites can't send here without
// the browser asking first, so they can't act with a visitor's cookie.
func readJSON(w http.ResponseWriter, r *http.Request, limit int64, v any) bool {
	if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/json") {
		fail(w, http.StatusUnsupportedMediaType, "Send JSON.")
		return false
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, limit)).Decode(v); err != nil {
		fail(w, http.StatusBadRequest, "That request could not be read.")
		return false
	}
	return true
}

func validDay(s string) bool {
	t, err := time.Parse(dayLayout, s)
	return err == nil && t.Year() >= 2000 && t.Year() < 2100
}

func cleanName(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if r := []rune(s); len(r) > maxName {
		s = string(r[:maxName])
	}
	return s
}

// MARK: Sync, for the Macs (private port)

func SyncHandler(s *Store, cfg Config) http.Handler {
	mux := http.NewServeMux()
	var wrong limiter
	from := newVisitors("") // nothing stands between the Macs and this port

	mux.HandleFunc("GET /api/sync/health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"app": "trimtime"})
	})

	mux.HandleFunc("POST /api/sync/join", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ TeamKey, Machine, Name string }
		if !readJSON(w, r, 4096, &b) {
			return
		}
		switch wrong.check(from.address(r), same(strings.TrimSpace(b.TeamKey), cfg.TeamKey)) {
		case lockedOut:
			fail(w, http.StatusTooManyRequests, "Too many wrong team keys. Try again in 15 minutes.")
			return
		case wrongKey:
			fail(w, http.StatusForbidden, "That’s not the team key.")
			return
		}
		name := cleanName(b.Name)
		if name == "" || len(b.Machine) < 16 || len(b.Machine) > 128 {
			fail(w, http.StatusBadRequest, "Enter your name.")
			return
		}
		token, isNew, at, err := s.Join(b.Machine, name)
		if errors.Is(err, ErrRevoked) {
			fail(w, http.StatusForbidden, "This Mac was removed from the team. Ask whoever runs the server.")
			return
		}
		if err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"token": token, "new": isNew, "instance": at.Instance, "syncs": at.Syncs})
	})

	device := func(h func(w http.ResponseWriter, r *http.Request, id string)) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
			if !ok || token == "" {
				fail(w, http.StatusUnauthorized, "This Mac isn’t connected.")
				return
			}
			id, err := s.DeviceByToken(token)
			if errors.Is(err, ErrNotFound) {
				fail(w, http.StatusUnauthorized, "The server no longer accepts this Mac.")
				return
			}
			if err != nil {
				failWith(w, err)
				return
			}
			h(w, r, id)
		}
	}

	mux.HandleFunc("PUT /api/sync/days", device(func(w http.ResponseWriter, r *http.Request, id string) {
		var b struct {
			Name string             `json:"name"`
			Days map[string][]Entry `json:"days"`
		}
		if !readJSON(w, r, 8<<20, &b) {
			return
		}
		b.Name = cleanName(b.Name)
		if b.Name == "" {
			fail(w, http.StatusBadRequest, "The name is empty.")
			return
		}
		for day, entries := range b.Days {
			if !validDay(day) {
				fail(w, http.StatusBadRequest, "Bad day: use YYYY-MM-DD.")
				return
			}
			for i, e := range entries {
				if e.Seconds < 0 || e.Seconds > 90000 { // 25 hours, for the day clocks go back
					fail(w, http.StatusBadRequest, "Bad time for "+day+".")
					return
				}
				entries[i].Project = cleanName(e.Project)
			}
		}
		at, err := s.PutDays(id, b.Name, b.Days)
		if err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "instance": at.Instance, "syncs": at.Syncs})
	}))

	// Leaving the team and taking your time with you.
	mux.HandleFunc("DELETE /api/sync/device", device(func(w http.ResponseWriter, r *http.Request, id string) {
		if err := s.RemoveDevice(id); err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	}))
	return mux
}

// MARK: Dashboard sign-in

// Secret signs the dashboard's cookies. It is kept in the data folder, so people
// stay signed in when the server restarts.
func Secret(dir string) ([]byte, error) {
	path := filepath.Join(dir, "secret")
	if b, err := os.ReadFile(path); err == nil && len(b) >= 32 {
		return b, nil
	}
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return nil, err
	}
	return b, os.WriteFile(path, b, 0o600)
}

type gate struct {
	passcode string
	key      []byte // depends on the passcode: changing it signs everyone out
	limiter
}

func newGate(passcode string, secret []byte) *gate {
	m := hmac.New(sha256.New, secret)
	m.Write([]byte("passcode:" + passcode))
	return &gate{passcode: passcode, key: m.Sum(nil)}
}

func (g *gate) sign(exp int64) string {
	m := hmac.New(sha256.New, g.key)
	m.Write([]byte(strconv.FormatInt(exp, 10)))
	return strconv.FormatInt(exp, 10) + "." + hex.EncodeToString(m.Sum(nil))
}

func (g *gate) open(r *http.Request) bool {
	c, err := r.Cookie(cookieName)
	if err != nil {
		return false
	}
	expText, _, _ := strings.Cut(c.Value, ".")
	exp, err := strconv.ParseInt(expText, 10, 64)
	return err == nil && exp > time.Now().Unix() && hmac.Equal([]byte(g.sign(exp)), []byte(c.Value))
}

// MARK: Dashboard and AI connector (the port that can be published)

func WebHandler(s *Store, cfg Config, secret []byte) http.Handler {
	mux := http.NewServeMux()
	g := newGate(cfg.Passcode, secret)
	from := newVisitors(cfg.TrustedProxy)
	static, _ := fs.Sub(webFiles, "web")
	files := http.FileServerFS(static)

	mux.HandleFunc("GET /", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-cache")
		files.ServeHTTP(w, r)
	})
	mux.HandleFunc("GET /robots.txt", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("User-agent: *\nDisallow: /\n"))
	})

	mux.HandleFunc("POST /api/unlock", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ Passcode string }
		if !readJSON(w, r, 1024, &b) {
			return
		}
		switch g.check(from.address(r), same(strings.TrimSpace(b.Passcode), g.passcode)) {
		case lockedOut:
			fail(w, http.StatusTooManyRequests, "Too many wrong passcodes. Try again in 15 minutes.")
			return
		case wrongKey:
			fail(w, http.StatusForbidden, "That’s not the team passcode.")
			return
		}
		exp := time.Now().Add(cookieDays * 24 * time.Hour)
		http.SetCookie(w, &http.Cookie{Name: cookieName, Value: g.sign(exp.Unix()), Path: "/", Expires: exp,
			HttpOnly: true, SameSite: http.SameSiteLaxMode,
			Secure: r.TLS != nil || strings.EqualFold(r.Header.Get("X-Forwarded-Proto"), "https")})
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	})

	signedIn := func(h http.HandlerFunc) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			if !g.open(r) {
				fail(w, http.StatusUnauthorized, "Enter the team passcode.")
				return
			}
			h(w, r)
		}
	}
	// ranged reads ?from=&to=. Both are optional: no from means since the start.
	ranged := func(h func(w http.ResponseWriter, r *http.Request, from, to string)) http.HandlerFunc {
		return signedIn(func(w http.ResponseWriter, r *http.Request) {
			from, to, err := dayRange(r.URL.Query().Get("from"), r.URL.Query().Get("to"))
			if err != nil {
				fail(w, http.StatusBadRequest, err.Error())
				return
			}
			h(w, r, from, to)
		})
	}

	mux.HandleFunc("GET /api/summary", ranged(func(w http.ResponseWriter, r *http.Request, from, to string) {
		projects, err := s.Projects(from, to)
		if err != nil {
			failWith(w, err)
			return
		}
		entries, err := s.Log(from, to, 0)
		if err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"projects": projects, "log": entries})
	}))

	mux.HandleFunc("GET /api/projects/{id}", ranged(func(w http.ResponseWriter, r *http.Request, from, to string) {
		id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		d, err := s.Project(id, from, to)
		if err != nil {
			failWith(w, err)
			return
		}
		entries, err := s.Log(from, to, id)
		if err != nil {
			failWith(w, err)
			return
		}
		all, err := s.Projects(from, to)
		if err != nil {
			failWith(w, err)
			return
		}
		var total int64
		for _, p := range all {
			total += p.Seconds
		}
		writeJSON(w, http.StatusOK, map[string]any{"project": d, "log": entries, "total": total})
	}))

	mux.HandleFunc("GET /api/log.csv", ranged(func(w http.ResponseWriter, r *http.Request, from, to string) {
		id, _ := strconv.ParseInt(r.URL.Query().Get("project"), 10, 64)
		entries, err := s.Log(from, to, id)
		if err != nil {
			failWith(w, err)
			return
		}
		w.Header().Set("Content-Type", "text/csv; charset=utf-8")
		w.Header().Set("Content-Disposition", `attachment; filename="trimtime-log.csv"`)
		w.Header().Set("Cache-Control", "no-store")
		c := csv.NewWriter(w)
		_ = c.Write([]string{"day", "project", "hours"})
		for _, e := range entries {
			_ = c.Write([]string{e.Day, csvText(e.Name), strconv.FormatFloat(float64(e.Seconds)/3600, 'f', 2, 64)})
		}
		c.Flush()
	}))

	edit := func(h func(id int64, name, key string, into int64) (int64, error)) http.HandlerFunc {
		return signedIn(func(w http.ResponseWriter, r *http.Request) {
			var b struct {
				Name string `json:"name"`
				Key  string `json:"key"`
				Into int64  `json:"into"`
			}
			if !readJSON(w, r, 4096, &b) {
				return
			}
			id, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
			result, err := h(id, cleanName(b.Name), b.Key, b.Into)
			if err != nil {
				failWith(w, err)
				return
			}
			writeJSON(w, http.StatusOK, map[string]int64{"id": result})
		})
	}
	mux.HandleFunc("POST /api/projects/{id}/rename", edit(func(id int64, name, _ string, _ int64) (int64, error) {
		if name == "" {
			return id, nil
		}
		return id, s.Rename(id, name)
	}))
	mux.HandleFunc("POST /api/projects/{id}/merge", edit(func(id int64, _, _ string, into int64) (int64, error) {
		return into, s.Merge(id, into)
	}))
	mux.HandleFunc("POST /api/projects/{id}/split", edit(func(id int64, _, key string, _ int64) (int64, error) {
		return s.Split(id, key)
	}))

	// Changes to several projects at once.
	mux.HandleFunc("POST /api/projects/merge", signedIn(func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			IDs  []int64 `json:"ids"`
			Into int64   `json:"into"`
			Name string  `json:"name"`
		}
		if !readJSON(w, r, 64<<10, &b) {
			return
		}
		if err := s.MergeAll(b.IDs, b.Into, cleanName(b.Name)); err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]int64{"id": b.Into})
	}))
	mux.HandleFunc("POST /api/projects/archive", signedIn(func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			IDs      []int64 `json:"ids"`
			Archived bool    `json:"archived"`
		}
		if !readJSON(w, r, 64<<10, &b) {
			return
		}
		if err := s.SetArchived(b.IDs, b.Archived); err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("POST /api/projects/delete", signedIn(func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			IDs     []int64 `json:"ids"`
			Confirm string  `json:"confirm"`
		}
		if !readJSON(w, r, 64<<10, &b) {
			return
		}
		// There is no way back from this, so the server insists on the second step too.
		if !strings.EqualFold(cleanName(b.Confirm), deleteWords(len(b.IDs))) {
			fail(w, http.StatusBadRequest, "Type “"+deleteWords(len(b.IDs))+"” to confirm.")
			return
		}
		if err := s.Delete(b.IDs, time.Now().Format(dayLayout)); err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("GET /api/archived", signedIn(func(w http.ResponseWriter, r *http.Request) {
		list, err := s.Archived()
		if err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"projects": list})
	}))

	mux.HandleFunc("GET /api/ignored", signedIn(func(w http.ResponseWriter, r *http.Request) {
		list, err := s.Ignored()
		if err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"words": list})
	}))
	mux.HandleFunc("POST /api/ignored", signedIn(func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			Word    string `json:"word"`
			Ignored bool   `json:"ignored"`
		}
		if !readJSON(w, r, 4096, &b) {
			return
		}
		b.Word = cleanName(b.Word)
		if b.Ignored && utf8.RuneCountInString(strings.TrimSpace(spaced(b.Word))) < 2 {
			fail(w, http.StatusBadRequest, "Use at least two letters or numbers.")
			return
		}
		if err := s.SetIgnored(b.Word, b.Ignored); err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
	}))

	mux.HandleFunc("GET /api/macs", signedIn(func(w http.ResponseWriter, r *http.Request) {
		macs, err := s.Macs(time.Now())
		if err != nil {
			failWith(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"macs": macs})
	}))

	if cfg.AIKey != "" {
		addAI(mux, s, cfg.AIKey)
	}
	return securityHeaders(mux)
}

// deleteWords is what has to be typed to delete n projects. The number makes sure that
// whoever types it knows how many are going.
func deleteWords(n int) string {
	if n == 1 {
		return "delete"
	}
	return fmt.Sprintf("delete %d", n)
}

// csvText stops a spreadsheet from running a project name as a formula.
func csvText(s string) string {
	if s != "" && strings.ContainsRune("=+-@\t\r", rune(s[0])) {
		return "'" + s
	}
	return s
}

func dayRange(from, to string) (string, string, error) {
	if from == "" {
		from = "2000-01-01"
	}
	if to == "" {
		to = "2099-12-31"
	}
	if !validDay(from) || !validDay(to) {
		return "", "", errors.New("Dates must look like 2026-12-31.")
	}
	if from > to {
		return "", "", errors.New("The start date is after the end date.")
	}
	return from, to, nil
}

func securityHeaders(h http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hd := w.Header()
		hd.Set("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
		hd.Set("X-Content-Type-Options", "nosniff")
		hd.Set("Referrer-Policy", "no-referrer")
		hd.Set("X-Frame-Options", "DENY")
		hd.Set("X-Robots-Tag", "noindex, nofollow")
		h.ServeHTTP(w, r)
	})
}
