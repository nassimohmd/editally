package team

import (
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"time"
)

// limiter refuses one address for a while after too many wrong keys from it. Everyone else
// can still get in, so nobody can lock the team out by guessing.
type limiter struct {
	mu       sync.Mutex
	failures map[string][]time.Time
	now      func() time.Time // for tests; nil means the real clock
}

type verdict int

const (
	allowed verdict = iota
	wrongKey
	lockedOut
)

// check counts a wrong key and says whether this address may go on. It looks and counts in one
// step, so many guesses sent at the same moment can't slip past the limit.
func (l *limiter) check(address string, right bool) verdict {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now
	if l.now != nil {
		now = l.now
	}
	t := now()
	if l.failures == nil {
		l.failures = map[string][]time.Time{}
	}
	// Forget old failures, of every address, so the list can't grow for ever.
	for a, times := range l.failures {
		for len(times) > 0 && t.Sub(times[0]) >= failureWindow {
			times = times[1:]
		}
		if len(times) == 0 {
			delete(l.failures, a)
		} else {
			l.failures[a] = times
		}
	}
	if len(l.failures[address]) >= maxFailures {
		return lockedOut
	}
	if right {
		return allowed
	}
	l.failures[address] = append(l.failures[address], t)
	return wrongKey
}

// visitors works out which address a request came from.
type visitors struct {
	proxy  string // host name of the only proxy whose X-Forwarded-For counts; empty for none
	lookup func(host string) ([]string, error)

	mu      sync.Mutex
	ips     []string
	expires time.Time
}

func newVisitors(proxy string) *visitors { return &visitors{proxy: proxy, lookup: net.LookupHost} }

// address is the visitor's own address. Requests through the published https address all arrive
// from the Tailscale container, which puts the real one in X-Forwarded-For. From anywhere else
// that header is ignored: whoever is guessing could write a new address in it each time.
func (v *visitors) address(r *http.Request) string {
	remote, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		remote = r.RemoteAddr
	}
	if v.isProxy(remote) {
		// A proxy adds to the end, so the last one is the one it saw itself.
		all := strings.Split(strings.Join(r.Header.Values("X-Forwarded-For"), ","), ",")
		if last := strings.TrimSpace(all[len(all)-1]); last != "" {
			remote = last
		}
	}
	return network(remote)
}

// network groups IPv6 addresses by /64, since one home or phone has a whole /64 to pick from.
func network(address string) string {
	ip, err := netip.ParseAddr(address)
	if err != nil {
		return address
	}
	ip = ip.Unmap().WithZone("")
	if ip.Is6() {
		if p, err := ip.Prefix(64); err == nil {
			return p.String()
		}
	}
	return ip.String()
}

func (v *visitors) isProxy(remote string) bool {
	if v.proxy == "" {
		return false
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	// Its address can change when the containers restart, so look again now and then.
	if time.Now().After(v.expires) {
		v.ips, _ = v.lookup(v.proxy) // not found: there is no proxy
		v.expires = time.Now().Add(30 * time.Second)
	}
	for _, ip := range v.ips {
		if network(ip) == network(remote) {
			return true
		}
	}
	return false
}
