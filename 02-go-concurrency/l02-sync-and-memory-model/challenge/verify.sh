#!/usr/bin/env bash
# Grades the cache module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the starter's cache_test.go is put back (put your own tests in other files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean (vet's
#      copylocks check included)
#   3. hidden tests, written below as an external test package (cache_test), check TTL
#      expiry with a fake clock, that concurrent misses for one key call the loader once,
#      that a slow load for one key doesn't block other keys, and stress the cache from
#      many goroutines
#   4. go test -race must pass, twice over (the race detector is required for this module)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    unrunnable "this module needs the race detector, which needs cgo (CGO_ENABLED=1) and a C compiler such as gcc."
fi

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cp "$DRILL_DIR/starter/cache_test.go" "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n "${2:-25}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/src/zz_verify_test.go" <<'GO'
package cache_test

import (
	"errors"
	"fmt"
	"math/rand/v2"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"example.com/cache"
)

type clock struct {
	mu sync.Mutex
	t  time.Time
}

func newClock() *clock { return &clock{t: time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC)} }

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *clock) Advance(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

func within(t *testing.T, d time.Duration, what string, f func()) {
	t.Helper()
	ch := make(chan struct{})
	go func() {
		defer close(ch)
		f()
	}()
	select {
	case <-ch:
	case <-time.After(d):
		t.Fatalf("%s did not return within %v", what, d)
	}
}

// waitFor polls cond for up to 5s.
func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		if cond() {
			return
		}
	}
	t.Fatalf("timed out waiting for %s", what)
}

func TestVerifyTTL(t *testing.T) {
	clk := newClock()
	var loads atomic.Int64
	c := cache.NewWithClock(10*time.Second, func(k string) (string, error) {
		return fmt.Sprintf("%s#%d", k, loads.Add(1)), nil
	}, clk.Now)

	v1, _ := c.Get("a")
	clk.Advance(10*time.Second - time.Nanosecond)
	if v, _ := c.Get("a"); v != v1 {
		t.Errorf("1ns before the TTL ran out, Get returned %q, want the cached %q", v, v1)
	}
	if n := c.Len(); n != 1 {
		t.Errorf("Len = %d with one fresh key, want 1", n)
	}
	clk.Advance(time.Nanosecond)
	if n := c.Len(); n != 0 {
		t.Errorf("Len = %d once the only key expired, want 0", n)
	}
	v2, _ := c.Get("a")
	if v2 == v1 || loads.Load() != 2 {
		t.Errorf("at exactly the TTL, Get returned %q after %d loads; want a fresh load", v2, loads.Load())
	}
	c.Get("b")
	c.Delete("a")
	if n := c.Len(); n != 1 {
		t.Errorf("Len = %d after Delete(a) with b cached, want 1", n)
	}
	if v, _ := c.Get("a"); v == v2 {
		t.Errorf("Get after Delete returned the deleted value %q", v)
	}
	if s := c.Stats(); s.Hits != 1 || s.Misses != 4 || s.Loads != 4 {
		t.Errorf("Stats = %+v, want Hits 1, Misses 4, Loads 4", s)
	}
}

// concurrentMiss starts n Gets for one key while the loader is held, then releases it.
func concurrentMiss(t *testing.T, n int, result error) {
	var loads atomic.Int64
	release := make(chan struct{})
	c := cache.New(time.Hour, func(k string) (int, error) {
		loads.Add(1)
		<-release
		if result != nil {
			return 0, result
		}
		return len(k), nil
	})
	var wg sync.WaitGroup
	vals := make([]int, n)
	errs := make([]error, n)
	for i := range n {
		wg.Add(1)
		go func() {
			defer wg.Done()
			vals[i], errs[i] = c.Get("instance-42")
		}()
	}
	waitFor(t, "the first load to start", func() bool { return loads.Load() >= 1 })
	time.Sleep(150 * time.Millisecond) // let the other callers arrive
	close(release)
	within(t, 5*time.Second, "the waiting Gets", wg.Wait)

	if l := loads.Load(); l != 1 {
		t.Errorf("%d goroutines asked for the same missing key at once: the loader was called %d times, want exactly 1", n, l)
	}
	for i := range n {
		if result == nil && (vals[i] != 11 || errs[i] != nil) {
			t.Fatalf("caller %d got %d, %v; want 11, nil (the one load's result)", i, vals[i], errs[i])
		}
		if result != nil && !errors.Is(errs[i], result) {
			t.Fatalf("caller %d got error %v; every caller waiting on a failed load gets its error", i, errs[i])
		}
	}
	s := c.Stats()
	if s.Hits+s.Misses != int64(n) || s.Loads != loads.Load() {
		t.Errorf("Stats = %+v after %d Gets and %d load(s); Hits+Misses must equal the Gets, Loads the loader calls", s, n, loads.Load())
	}
	if result != nil {
		loads.Store(0)
		release = make(chan struct{})
		close(release)
		if _, err := c.Get("instance-42"); !errors.Is(err, result) || loads.Load() != 1 {
			t.Errorf("a failed load must not be cached: the next Get should call the loader again")
		}
	}
}

func TestVerifyConcurrentMissLoadsOnce(t *testing.T)   { concurrentMiss(t, 50, nil) }
func TestVerifyConcurrentMissSharesError(t *testing.T) { concurrentMiss(t, 20, errors.New("metadata API: 503")) }

func TestVerifySlowKeyDoesNotBlockOthers(t *testing.T) {
	release := make(chan struct{})
	defer close(release)
	started := make(chan struct{})
	c := cache.New(time.Hour, func(k string) (string, error) {
		if k == "slow" {
			close(started)
			<-release
		}
		return "v-" + k, nil
	})
	go c.Get("slow")
	<-started
	within(t, time.Second, "Get(\"fast\") while another key's load was still running", func() {
		if v, err := c.Get("fast"); v != "v-fast" || err != nil {
			t.Errorf("Get(fast) = %q, %v", v, err)
		}
		c.Get("fast")
	})
	within(t, time.Second, "Len, Stats and Delete while a load was running", func() {
		c.Len()
		c.Stats()
		c.Delete("fast")
	})
}

func TestVerifyNoDuplicateLoadsUnderStress(t *testing.T) {
	clk := newClock() // never advances: nothing expires
	var loads [16]atomic.Int64
	c := cache.NewWithClock(time.Minute, func(k int) (int, error) {
		loads[k].Add(1)
		time.Sleep(time.Duration(1+k%4) * time.Millisecond)
		return k * k, nil
	}, clk.Now)
	var wg sync.WaitGroup
	for g := range 64 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range 300 {
				k := (g + i) % 16
				if v, err := c.Get(k); v != k*k || err != nil {
					t.Errorf("Get(%d) = %d, %v; want %d", k, v, err, k*k)
					return
				}
			}
		}()
	}
	within(t, 30*time.Second, "64 goroutines doing 300 Gets each", wg.Wait)
	for k := range loads {
		if n := loads[k].Load(); n != 1 {
			t.Errorf("key %d was loaded %d times; with nothing expiring and no errors, each key must be loaded exactly once", k, n)
		}
	}
	if s := c.Stats(); s.Hits+s.Misses != 64*300 || s.Loads != 16 {
		t.Errorf("Stats = %+v; want Hits+Misses = %d and Loads = 16", s, 64*300)
	}
}

func TestVerifyStress(t *testing.T) {
	clk := newClock()
	var loads atomic.Int64
	c := cache.NewWithClock(50*time.Millisecond, func(k string) (string, error) {
		n := loads.Add(1)
		if n%17 == 0 {
			return "", errors.New("transient")
		}
		return "value-of-" + k, nil
	}, clk.Now)
	stop := make(chan struct{})
	var bg sync.WaitGroup
	bg.Add(1)
	go func() { // time moves on, keys get deleted, the dashboard polls
		defer bg.Done()
		for {
			select {
			case <-stop:
				return
			default:
			}
			clk.Advance(time.Duration(rand.IntN(20)) * time.Millisecond)
			c.Delete(fmt.Sprint("k", rand.IntN(40)))
			c.Len()
			c.Stats()
			time.Sleep(100 * time.Microsecond)
		}
	}()
	var wg sync.WaitGroup
	var gets atomic.Int64
	for range 32 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 2000 {
				k := fmt.Sprint("k", rand.IntN(40))
				v, err := c.Get(k)
				gets.Add(1)
				if err == nil && v != "value-of-"+k {
					t.Errorf("Get(%q) = %q", k, v)
					return
				}
			}
		}()
	}
	within(t, 60*time.Second, "the stress test", wg.Wait)
	close(stop)
	bg.Wait()
	s := c.Stats()
	if s.Hits+s.Misses != gets.Load() || s.Loads != loads.Load() {
		t.Errorf("Stats = %+v after %d Gets and %d loads; the counters lost updates", s, gets.Load(), loads.Load())
	}
}
GO

info "go test -race, twice (your tests, the starter's tests, and the hidden tests)"
if ! go test -race -count=2 -timeout 240s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A12 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the package crashed under test (see above)."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE)' "$T/.out" | awk '!seen[$0]++' | head -n 30 | sed 's/^/    /' >&2
    grep -q 'WARNING: DATA RACE' "$T/.out" && grep -m1 -A16 'WARNING: DATA RACE' "$T/.out" | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the cache is race-free, loads each missing key once however many callers ask, expires on time, and keeps slow keys from blocking fast ones."
