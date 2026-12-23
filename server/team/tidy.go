package team

import (
	"database/sql"
	"errors"
	"strings"
	"time"
)

// Archived projects and ignored words only hide time from the dashboard and the AI connector.
// The Macs' totals stay as they are, so both can be undone. Deleting can't.

// MARK: Archive

func (s *Store) SetArchived(ids []int64, archived bool) error {
	return s.tx(func(tx *sql.Tx) error {
		for _, id := range ids {
			if err := affected(tx.Exec(`UPDATE projects SET archived = ? WHERE id = ?`, archived, id)); err != nil {
				return err
			}
		}
		return nil
	})
}

// MARK: Delete

// Delete removes projects and their time for good. The Macs still have theirs and may send an old
// day again, so time up to now is refused from here on. New work after that starts a new project.
func (s *Store) Delete(ids []int64, today string) error {
	return s.tx(func(tx *sql.Tx) error {
		for _, id := range ids {
			// Names hidden by an ignored word weren't on the page, so they stay.
			names, err := stringsIn(tx, `SELECT norm FROM names WHERE project_id = ? AND ignored = 0`, id)
			if err != nil {
				return err
			}
			if len(names) == 0 {
				return ErrNotFound
			}
			for _, n := range names {
				// A Mac east of the server may already be a day ahead.
				if _, err := tx.Exec(`INSERT OR REPLACE INTO deleted (norm, through)
					SELECT ?1, MAX(?2, COALESCE((SELECT MAX(day) FROM totals WHERE norm = ?1), ''))`, n, today); err != nil {
					return err
				}
				if _, err := tx.Exec(`DELETE FROM totals WHERE norm = ?`, n); err != nil {
					return err
				}
				if _, err := tx.Exec(`DELETE FROM names WHERE norm = ?`, n); err != nil {
					return err
				}
			}
			if _, err := tx.Exec(`DELETE FROM projects WHERE id = ?1 AND NOT EXISTS (SELECT 1 FROM names WHERE project_id = ?1)`, id); err != nil {
				return err
			}
		}
		return nil
	})
}

func wasDeleted(tx *sql.Tx, norm, day string) (bool, error) {
	var n int
	err := tx.QueryRow(`SELECT COUNT(*) FROM deleted WHERE norm = ? AND through >= ?`, norm, day).Scan(&n)
	return n > 0, err
}

// MARK: Ignored words

// Ignored is a word (or a few in a row) that keeps projects off the dashboard, and the names it hides.
type Ignored struct {
	Word  string   `json:"word"`
	Hides []string `json:"hides"`
}

// spaced is a name as " word word ", so that "test" is found in "Test_2" but not in "Contest".
func spaced(name string) string {
	return " " + strings.Join(wordRE.FindAllString(strings.ToLower(name), -1), " ") + " "
}

func hides(word, label string) bool {
	w := spaced(word)
	return strings.TrimSpace(w) != "" && strings.Contains(spaced(label), w)
}

func hiddenBy(words []string, label string) bool {
	for _, w := range words {
		if hides(w, label) {
			return true
		}
	}
	return false
}

const allIgnored = `SELECT word FROM ignored ORDER BY word COLLATE NOCASE`

func (s *Store) Ignored() ([]Ignored, error) {
	words, err := stringsIn(s.db, allIgnored)
	if err != nil {
		return nil, err
	}
	labels, err := stringsIn(s.db, `SELECT label FROM names WHERE ignored = 1 ORDER BY label COLLATE NOCASE`)
	if err != nil {
		return nil, err
	}
	out := []Ignored{}
	for _, w := range words {
		i := Ignored{w, []string{}}
		for _, l := range labels {
			if hides(w, l) {
				i.Hides = append(i.Hides, l)
			}
		}
		out = append(out, i)
	}
	return out, nil
}

// SetIgnored adds or removes a word, and hides or shows the names it matches.
func (s *Store) SetIgnored(word string, on bool) error {
	return s.tx(func(tx *sql.Tx) error {
		var err error
		if on {
			_, err = tx.Exec(`INSERT OR IGNORE INTO ignored (word) VALUES (?)`, word)
		} else {
			_, err = tx.Exec(`DELETE FROM ignored WHERE word = ?`, word)
		}
		if err != nil {
			return err
		}
		words, err := stringsIn(tx, allIgnored)
		if err != nil {
			return err
		}
		labels, err := stringsIn(tx, `SELECT label FROM names`)
		if err != nil {
			return err
		}
		for _, l := range labels {
			if _, err := tx.Exec(`UPDATE names SET ignored = ?1 WHERE label = ?2 AND ignored <> ?1`, hiddenBy(words, l), l); err != nil {
				return err
			}
		}
		return nil
	})
}

// MARK: Merging several

// MergeAll makes every name of `ids` count as `into`, one of them, under a new name if there is one.
func (s *Store) MergeAll(ids []int64, into int64, name string) error {
	return s.tx(func(tx *sql.Tx) error {
		merged := 0
		for _, id := range ids {
			if id == into {
				continue
			}
			if err := merge(tx, id, into); err != nil {
				return err
			}
			merged++
		}
		if merged == 0 {
			return errors.New("pick at least two projects")
		}
		if name == "" {
			return nil
		}
		return affected(tx.Exec(`UPDATE projects SET name = ? WHERE id = ?`, name, into))
	})
}

// MARK: Are the Macs syncing?

// quietAfter is how long a Mac may go unheard. A MacBook that sleeps over a weekend is fine.
const quietAfter = 3 * 24 * time.Hour

// Mac deliberately has no time in it: only whether sync works.
type Mac struct {
	Name    string `json:"name"`
	Syncing bool   `json:"syncing"`
}

func (s *Store) Macs(now time.Time) ([]Mac, error) {
	devices, err := s.Devices()
	if err != nil {
		return nil, err
	}
	out := []Mac{}
	for _, d := range devices {
		if !d.Revoked {
			out = append(out, Mac{d.Name, now.Sub(time.Unix(d.LastSeen, 0)) < quietAfter})
		}
	}
	return out, nil
}
