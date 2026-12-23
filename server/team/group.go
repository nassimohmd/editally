package team

import (
	"database/sql"
	"regexp"
	"strings"
	"time"
	"unicode"
)

// Grouping puts videos from one shoot under one project, going by their names and dates:
// "F1 Thursday" and "F1 second" become "F1". Names must start the same way, and the work
// must be close in time, so next year's shoot for the same client is a project of its own.
//
// It only ever decides where a new name goes. After that the name stays put, so whatever
// people rename, merge or split on the dashboard is never undone.

const (
	sureDays  = 30 // a clear match: a code ("F1"), two or more words, or a whole name
	looseDays = 7  // one ordinary shared word
)

var (
	wordRE  = regexp.MustCompile(`[\p{L}\p{N}]+`)
	noiseRE = regexp.MustCompile(`^(\d+|(v|ver|ep|e|part|pt)\d+)$`)
)

func set(words string) map[string]bool {
	m := map[string]bool{}
	for _, w := range strings.Fields(words) {
		m[w] = true
	}
	return m
}

// noise says which version, episode or date it is, not what it is about.
var noise = set(`copy final draft version ver v ep episode part pt edit export old backup
	jan january feb february mar march apr april may jun june jul july aug august sep sept september
	oct october nov november dec december
	monday tuesday wednesday thursday friday saturday sunday`)

var (
	articles = set(`the a an`)
	joiners  = set(`vs x and of for in on at to with the a an`)
)

// common words don't show by themselves that two names belong together.
var common = set(`a an the of and for in on at to x vs with my our new first second third day days week
	project untitled test temp misc help sample demo template
	video videos reel reels short shorts clip clips film movie teaser trailer promo intro outro recap highlight highlights
	interview interviews podcast vlog bts behind scene scenes gopro drone broll footage social content post story stories
	event events party wedding birthday bday hbd launch award awards night gala match game goal goals club team league
	football tennis swimming basketball sport sports music hype love best top big full main master
	slideshow transition transitions logo animation gfx vfx sfx photoshop lightroom classic
	abu dhabi dubai sharjah uae saudi riyadh jeddah doha qatar london mumbai india`)

type word struct {
	key      string // lower case, without a plural s, for comparing
	from, to int    // where it is in the name
	code     bool   // looks like a code or brand: F1, BGP
}

func split(name string) []word {
	shouting := !strings.ContainsFunc(name, unicode.IsLower)
	var out []word
	for _, at := range wordRE.FindAllStringIndex(name, -1) {
		text := name[at[0]:at[1]]
		key := strings.ToLower(text)
		isNoise := noise[key] || noiseRE.MatchString(key)
		letters := strings.ContainsFunc(text, unicode.IsLetter)
		digits := strings.ContainsFunc(text, unicode.IsDigit)
		caps := !shouting && len(text) >= 2 && len(text) <= 5 && !strings.ContainsFunc(text, unicode.IsLower)
		if len(key) > 4 && !common[key] {
			key = strings.TrimSuffix(key, "s")
		}
		out = append(out, word{key, at[0], at[1], letters && !isNoise && !common[key] && (digits || caps)})
	}
	if len(out) > 1 && articles[out[0].key] {
		out = out[1:]
	}
	return out
}

func (w word) vague() bool { return common[w.key] || noise[w.key] || noiseRE.MatchString(w.key) }

// shared finds how many words two names have in common at the start. The counts can differ:
// "Mina Cup" and "Minacup" match.
func shared(a, b []word) (na, nb int) {
	i, j, ta, tb := 0, 0, "", ""
	for {
		switch {
		case len(ta) <= len(tb) && i < len(a):
			ta += a[i].key
			i++
		case j < len(b):
			tb += b[j].key
			j++
		default:
			return
		}
		if ta == tb {
			na, nb = i, j
		} else if !strings.HasPrefix(ta, tb) && !strings.HasPrefix(tb, ta) {
			return
		}
	}
}

func onlyNoise(words []word) bool {
	for _, w := range words {
		if !noise[w.key] && !noiseRE.MatchString(w.key) {
			return false
		}
	}
	return true
}

// closeness says how many days apart two names may be and still be one shoot. 0: not related.
// length is how much of the names matches, to pick the best of several.
func closeness(a, b string) (days, length int) {
	wa, wb := split(a), split(b)
	na, nb := shared(wa, wb)
	clear, code := false, false
	for _, w := range append(append([]word{}, wa[:na]...), wb[:nb]...) {
		clear = clear || !w.vague()
		code = code || w.code
	}
	if !clear {
		return 0, 0
	}
	for _, w := range wa[:na] {
		length += len(w.key)
	}
	if code || max(na, nb) >= 2 || onlyNoise(wa[na:]) || onlyNoise(wb[nb:]) {
		return sureDays, length
	}
	return looseDays, length
}

// groupName is what a project's names have in common, as the first one writes it.
func groupName(labels []string) string {
	words := split(labels[0])
	n := len(words)
	for _, l := range labels[1:] {
		na, _ := shared(words, split(l))
		n = min(n, na)
	}
	for len(labels) > 1 && n > 1 && (noise[words[n-1].key] || joiners[words[n-1].key] || noiseRE.MatchString(words[n-1].key)) {
		n--
	}
	if n == 0 {
		return ""
	}
	if n == len(words) {
		return labels[0]
	}
	return labels[0][words[0].from:words[n-1].to]
}

func gap(day, from, to string) int {
	d, _ := time.Parse(dayLayout, day)
	a, _ := time.Parse(dayLayout, from)
	b, _ := time.Parse(dayLayout, to)
	switch {
	case d.Before(a):
		return int(a.Sub(d).Hours() / 24)
	case d.After(b):
		return int(d.Sub(b).Hours() / 24)
	}
	return 0
}

// findGroup returns the project a new name belongs to, or 0. Never an archived one: new work has to show up.
func findGroup(tx *sql.Tx, label, day string, not int64) (int64, error) {
	rows, err := tx.Query(`SELECT n.project_id, n.label, MIN(t.day), MAX(t.day)
		FROM names n JOIN totals t ON t.norm = n.norm JOIN projects p ON p.id = n.project_id
		WHERE n.project_id <> ? AND p.archived = 0 GROUP BY n.norm ORDER BY n.project_id`, not)
	if err != nil {
		return 0, err
	}
	defer rows.Close()
	var best int64
	bestLength, bestGap := 0, 0
	for rows.Next() {
		var id int64
		var other, from, to string
		if err := rows.Scan(&id, &other, &from, &to); err != nil {
			return 0, err
		}
		days, length := closeness(label, other)
		apart := gap(day, from, to)
		if days == 0 || apart > days {
			continue
		}
		if best == 0 || length > bestLength || length == bestLength && apart < bestGap {
			best, bestLength, bestGap = id, length, apart
		}
	}
	return best, rows.Err()
}

// nameGroup names a project after what its videos share, unless someone named it by hand.
func nameGroup(tx *sql.Tx, id int64) error {
	var byHand bool
	if err := tx.QueryRow(`SELECT named FROM projects WHERE id = ?`, id).Scan(&byHand); err != nil || byHand {
		return err
	}
	labels, err := stringsIn(tx, `SELECT label FROM names WHERE project_id = ? AND ignored = 0 ORDER BY rowid`, id)
	if err != nil || len(labels) == 0 {
		return err
	}
	name := groupName(labels)
	if name == "" {
		return nil
	}
	// The same client's earlier shoot may already have this name: add the month.
	var twin int
	if err := tx.QueryRow(`SELECT COUNT(*) FROM projects WHERE id < ? AND name = ? COLLATE NOCASE`, id, name).Scan(&twin); err != nil {
		return err
	}
	if twin > 0 && len(labels) > 1 {
		var first sql.NullString
		if err := tx.QueryRow(`SELECT MIN(t.day) FROM totals t JOIN names n ON n.norm = t.norm WHERE n.project_id = ?`, id).Scan(&first); err != nil {
			return err
		}
		if d, err := time.Parse(dayLayout, first.String); err == nil {
			name += d.Format(" (Jan 2006)")
		}
	}
	_, err = tx.Exec(`UPDATE projects SET name = ? WHERE id = ?`, name, id)
	return err
}

// groupExisting runs once, for names stored before grouping existed.
func groupExisting(tx *sql.Tx) error {
	rows, err := tx.Query(`SELECT p.id, n.label, MIN(t.day) FROM projects p JOIN names n ON n.project_id = p.id
		JOIN totals t ON t.norm = n.norm GROUP BY p.id
		HAVING COUNT(DISTINCT n.norm) = 1 AND p.name = n.label ORDER BY MIN(t.day), p.id`)
	if err != nil {
		return err
	}
	type single struct {
		id         int64
		label, day string
	}
	var list []single
	for rows.Next() {
		var s single
		if err := rows.Scan(&s.id, &s.label, &s.day); err != nil {
			rows.Close()
			return err
		}
		list = append(list, s)
	}
	rows.Close()
	for _, s := range list {
		into, err := findGroup(tx, s.label, s.day, s.id)
		if err != nil {
			return err
		}
		if into == 0 {
			continue
		}
		if _, err := tx.Exec(`UPDATE names SET project_id = ? WHERE project_id = ?`, into, s.id); err != nil {
			return err
		}
		if _, err := tx.Exec(`DELETE FROM projects WHERE id = ?`, s.id); err != nil {
			return err
		}
		if err := nameGroup(tx, into); err != nil {
			return err
		}
	}
	return nil
}
