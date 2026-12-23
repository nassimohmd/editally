package team

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestLimiterIsPerAddress(t *testing.T) {
	clock := time.Unix(1_000_000, 0)
	l := limiter{now: func() time.Time { return clock }}
	for i := range maxFailures {
		if v := l.check("a", false); v != wrongKey {
			t.Fatalf("try %d: %v", i, v)
		}
	}
	// "a" is locked out, even with the right key. "b" isn't.
	if l.check("a", true) != lockedOut || l.check("b", true) != allowed || l.check("b", false) != wrongKey {
		t.Fatal("the limit should hold for one address only")
	}
	clock = clock.Add(failureWindow)
	if l.check("a", true) != allowed {
		t.Fatal("the lock should end")
	}
	if len(l.failures) != 0 {
		t.Fatalf("old failures should be forgotten: %v", l.failures)
	}
}

func TestVisitorAddress(t *testing.T) {
	v := &visitors{proxy: "proxy", lookup: func(string) ([]string, error) { return []string{"172.24.0.3"}, nil }}
	for _, c := range []struct{ remote, forwarded, want string }{
		{"192.0.2.7:5000", "", "192.0.2.7"},
		{"192.0.2.7:5000", "198.51.100.1", "192.0.2.7"}, // not the proxy: the header is a lie
		{"172.24.0.3:5000", "198.51.100.1", "198.51.100.1"},
		{"172.24.0.3:5000", "203.0.113.9, 198.51.100.1", "198.51.100.1"}, // only what the proxy added
		{"172.24.0.3:5000", "", "172.24.0.3"},
		{"172.24.0.3:5000", "2001:db8:1:2:3::4", "2001:db8:1:2::/64"},
		{"[::ffff:192.0.2.7]:5000", "", "192.0.2.7"},
	} {
		r := httptest.NewRequest("POST", "/", nil)
		r.RemoteAddr = c.remote
		if c.forwarded != "" {
			r.Header.Set("X-Forwarded-For", c.forwarded)
		}
		if got := v.address(r); got != c.want {
			t.Errorf("%s via %q: got %s, want %s", c.remote, c.forwarded, got, c.want)
		}
	}
	// Without a proxy on the network, nobody's header counts.
	none := &visitors{proxy: "proxy", lookup: func(string) ([]string, error) { return nil, errors.New("no such host") }}
	r := httptest.NewRequest("POST", "/", nil)
	r.RemoteAddr = "172.24.0.3:1"
	r.Header.Set("X-Forwarded-For", "198.51.100.1")
	if got := none.address(r); got != "172.24.0.3" {
		t.Fatal(got)
	}
}

// Someone guessing through the published address can't lock the team out.
func TestGuessingLocksOutOnlyTheGuesser(t *testing.T) {
	e := setup(t)
	c := cfg
	c.TrustedProxy = "localhost" // the test's own requests stand in for the proxy
	web := httptest.NewServer(WebHandler(e.store, c, make([]byte, 32)))
	defer web.Close()
	unlock := func(from, passcode string) int {
		r, _ := http.NewRequest("POST", web.URL+"/api/unlock", jsonBody(map[string]string{"passcode": passcode}))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("X-Forwarded-For", from)
		res, err := http.DefaultClient.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		return res.StatusCode
	}
	for range maxFailures {
		if got := unlock("198.51.100.1", "guess"); got != 403 {
			t.Fatal(got)
		}
	}
	if got := unlock("198.51.100.1", cfg.Passcode); got != 429 {
		t.Fatal("the guesser should be locked out:", got)
	}
	if got := unlock("203.0.113.5", cfg.Passcode); got != 200 {
		t.Fatal("a colleague should still get in:", got)
	}
}
