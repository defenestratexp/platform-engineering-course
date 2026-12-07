#!/usr/bin/env bash
# Grades the scan module in work/. Everything runs on a temporary copy, offline, with the
# vendored golang.org/x/sync, so your files are never changed:
#   1. the starter's scan_test.go is put back (put your own tests in other files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. hidden tests, written below as an external test package (scan_test), start a fake
#      fleet in-process (net/http/httptest). The fake endpoints answer after a delay with
#      a chosen status, and the server side measures how many requests were in flight at
#      once, how many started, and which were cancelled. The tests check the concurrency
#      cap, per-host timeouts, the overall deadline, both modes, sorting, timing, and that
#      no goroutine is left behind
#   4. go test -race must pass (the race detector is required for this module)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade runs offline)."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=vendor

cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    unrunnable "this module needs the race detector, which needs cgo (CGO_ENABLED=1) and a C compiler such as gcc."
fi

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cp "$DRILL_DIR/starter/scan_test.go" "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n "${2:-25}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(find . -name '*.go' -not -path './vendor/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/src/zz_verify_test.go" <<'GO'
package scan_test

import (
	"context"
	"errors"
	"fmt"
	"math/rand/v2"
	"net"
	"net/http"
	"net/http/httptest"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"example.com/scan"
)

// fleet is a fake fleet: /h/NAME?delay=MS&status=CODE answers after MS milliseconds.
type fleet struct {
	srv       *httptest.Server
	inflight  atomic.Int64
	peak      atomic.Int64
	started   atomic.Int64
	cancelled atomic.Int64
	conns     atomic.Int64 // open connections
	mu        sync.Mutex
	seen      map[string]int
}

func newFleet(t *testing.T) *fleet {
	f := &fleet{seen: map[string]int{}}
	f.srv = httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.started.Add(1)
		f.mu.Lock()
		f.seen[r.URL.String()]++
		f.mu.Unlock()
		n := f.inflight.Add(1)
		defer f.inflight.Add(-1)
		for {
			p := f.peak.Load()
			if n <= p || f.peak.CompareAndSwap(p, n) {
				break
			}
		}
		delay, _ := strconv.Atoi(r.URL.Query().Get("delay"))
		status, _ := strconv.Atoi(r.URL.Query().Get("status"))
		if status == 0 {
			status = 200
		}
		tm := time.NewTimer(time.Duration(delay) * time.Millisecond)
		defer tm.Stop()
		select {
		case <-tm.C:
			w.WriteHeader(status)
			fmt.Fprintf(w, "status %d\n", status)
		case <-r.Context().Done():
			f.cancelled.Add(1)
		}
	}))
	f.srv.Config.ConnState = func(_ net.Conn, st http.ConnState) {
		switch st {
		case http.StateNew:
			f.conns.Add(1)
		case http.StateClosed, http.StateHijacked:
			f.conns.Add(-1)
		}
	}
	f.srv.Start()
	t.Cleanup(f.srv.Close)
	return f
}

func (f *fleet) url(name string, delayMS, status int) string {
	return fmt.Sprintf("%s/h/%s?delay=%d&status=%d", f.srv.URL, name, delayMS, status)
}

// drained waits for the server to have no request in flight.
func (f *fleet) drained(t *testing.T, within time.Duration, why string) {
	t.Helper()
	deadline := time.Now().Add(within)
	for f.inflight.Load() > 0 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if n := f.inflight.Load(); n > 0 {
		t.Errorf("%s: the server still had %d request(s) in flight %v after Scan returned; cancel requests you no longer need", why, n, within)
	}
}

func (f *fleet) noLeaks(t *testing.T, c *http.Client, base int, what string) {
	t.Helper()
	c.CloseIdleConnections()
	for deadline := time.Now().Add(3 * time.Second); f.conns.Load() > 0 && time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		c.CloseIdleConnections()
	}
	if n := f.conns.Load(); n > 0 {
		t.Errorf("%s: %d connection(s) to the fleet were still open after Scan returned and the client closed its idle connections. A response body that is never closed keeps its connection busy forever: close every body.", what, n)
	}
	deadline := time.Now().Add(3 * time.Second)
	n := runtime.NumGoroutine()
	for n > base && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
		c.CloseIdleConnections()
		n = runtime.NumGoroutine()
	}
	if n > base {
		buf := make([]byte, 1<<20)
		buf = buf[:runtime.Stack(buf, true)]
		var keep []string
		for _, g := range strings.Split(string(buf), "\n\n") {
			if strings.Contains(g, "example.com/scan.") || strings.Contains(g, "net/http.(*persistConn)") {
				keep = append(keep, g)
			}
		}
		if len(keep) > 4 {
			keep = keep[:4]
		}
		t.Errorf("%s: %d goroutine(s) still running 3s after Scan returned (unclosed response bodies keep connection goroutines alive). Some of them:\n%s", what, n-base, strings.Join(keep, "\n\n"))
	}
}

func scanWithin(t *testing.T, d time.Duration, ctx context.Context, c *http.Client, eps []string, opt scan.Options) ([]scan.Result, error, time.Duration) {
	t.Helper()
	var res []scan.Result
	var err error
	ch := make(chan struct{})
	start := time.Now()
	go func() {
		defer close(ch)
		res, err = scan.Scan(ctx, c, eps, opt)
	}()
	select {
	case <-ch:
	case <-time.After(d):
		t.Fatalf("Scan did not return within %v", d)
	}
	return res, err, time.Since(start)
}

func checkShape(t *testing.T, eps []string, res []scan.Result) map[string]scan.Result {
	t.Helper()
	want := slices.Clone(eps)
	slices.Sort(want)
	var got []string
	m := map[string]scan.Result{}
	for _, r := range res {
		got = append(got, r.Endpoint)
		m[r.Endpoint] = r
	}
	if !slices.Equal(got, want) {
		t.Fatalf("Scan returned %d results; want exactly one per endpoint (%d), sorted by Endpoint", len(res), len(eps))
	}
	for _, r := range res {
		if r.Healthy != (r.Status >= 200 && r.Status <= 299) {
			t.Errorf("%s: Status %d but Healthy %v", r.Endpoint, r.Status, r.Healthy)
		}
		if (r.Err != nil) == (r.Status != 0) {
			t.Errorf("%s: Status %d with Err %v; a result has a status or an error, not both or neither", r.Endpoint, r.Status, r.Err)
		}
	}
	return m
}

func TestVerifyConcurrencyCap(t *testing.T) {
	f := newFleet(t)
	c := f.srv.Client()
	base := runtime.NumGoroutine()
	var eps []string
	for i := range 30 {
		eps = append(eps, f.url(fmt.Sprintf("node-%03d", (i*7)%30), 100, 200))
	}
	rand.Shuffle(len(eps), func(i, j int) { eps[i], eps[j] = eps[j], eps[i] })
	res, err, el := scanWithin(t, 10*time.Second, context.Background(), c, eps, scan.Options{Concurrency: 5, PerHost: 2 * time.Second})
	if err != nil {
		t.Fatalf("Scan of 30 healthy endpoints = %v; want nil", err)
	}
	m := checkShape(t, eps, res)
	for _, e := range eps {
		if r := m[e]; r.Status != 200 || !r.Healthy {
			t.Fatalf("%s: %+v; want 200, healthy", e, r)
		}
	}
	if p := f.peak.Load(); p > 5 {
		t.Errorf("the server saw %d requests in flight at once with Concurrency 5", p)
	} else if p < 4 {
		t.Errorf("the server never saw more than %d requests in flight with Concurrency 5 and 30 slow endpoints; keep the limit busy", p)
	}
	if el < 550*time.Millisecond || el > 1500*time.Millisecond {
		t.Errorf("30 endpoints x 100ms at Concurrency 5 took %v; want about 600ms", el.Round(time.Millisecond))
	}
	f.mu.Lock()
	for u, n := range f.seen {
		if n != 1 {
			t.Errorf("%s was requested %d times; want once", u, n)
		}
	}
	f.mu.Unlock()
	f.noLeaks(t, c, base, "a healthy scan")
}

func TestVerifyPerHostAndStatuses(t *testing.T) {
	f := newFleet(t)
	c := f.srv.Client()
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	refused := "http://" + ln.Addr().String() + "/h/gone"
	ln.Close()
	base := runtime.NumGoroutine()
	eps := []string{
		f.url("hung-1", 3000, 200), f.url("hung-2", 3000, 200), f.url("hung-3", 3000, 200),
		f.url("ok-1", 10, 200), f.url("ok-2", 10, 204), f.url("sick", 10, 503), f.url("teapot", 10, 418),
		refused,
	}
	res, err, el := scanWithin(t, 10*time.Second, context.Background(), c, eps, scan.Options{Concurrency: 4, PerHost: 150 * time.Millisecond})
	if err != nil {
		t.Errorf("CollectAll Scan = %v; want nil even with unhealthy endpoints", err)
	}
	m := checkShape(t, eps, res)
	for _, e := range eps[:3] {
		if r := m[e]; r.Status != 0 || !errors.Is(r.Err, context.DeadlineExceeded) {
			t.Errorf("%s (3s to answer, PerHost 150ms): %+v; want Status 0 and an Err wrapping context.DeadlineExceeded", e, r)
		}
	}
	for e, want := range map[string]int{eps[3]: 200, eps[4]: 204, eps[5]: 503, eps[6]: 418} {
		if r := m[e]; r.Status != want || r.Err != nil {
			t.Errorf("%s: %+v; want Status %d, no error", e, r, want)
		}
	}
	if r := m[refused]; r.Err == nil || r.Status != 0 {
		t.Errorf("%s (connection refused): %+v; want Status 0 and the error", refused, r)
	}
	if el > 900*time.Millisecond {
		t.Errorf("Scan took %v; three hung endpoints with PerHost 150ms should cost about 150ms", el.Round(time.Millisecond))
	}
	f.drained(t, 300*time.Millisecond, "per-host timeouts")
	f.noLeaks(t, c, base, "a scan with timeouts")
}

func TestVerifyOverallDeadline(t *testing.T) {
	for _, mode := range []scan.Mode{scan.CollectAll, scan.FailFast} {
		f := newFleet(t)
		c := f.srv.Client()
		base := runtime.NumGoroutine()
		var eps []string
		for i := range 40 {
			eps = append(eps, f.url(fmt.Sprintf("dc-%02d", i), 300, 200))
		}
		ctx, cancel := context.WithTimeout(context.Background(), 400*time.Millisecond)
		res, err, el := scanWithin(t, 10*time.Second, ctx, c, eps, scan.Options{Concurrency: 4, PerHost: 5 * time.Second, Mode: mode})
		cancel()
		if !errors.Is(err, context.DeadlineExceeded) {
			t.Errorf("mode %d: a 400ms deadline over ~3s of work: Scan = %v; want context.DeadlineExceeded", mode, err)
		}
		if el > 520*time.Millisecond {
			t.Errorf("mode %d: Scan returned %v after starting with a 400ms deadline; want within 100ms of the deadline", mode, el.Round(time.Millisecond))
		}
		m := checkShape(t, eps, res)
		done := 0
		for _, r := range m {
			if r.Status == 200 {
				done++
			}
		}
		if done < 3 || done > 8 {
			t.Errorf("mode %d: %d endpoints finished; at Concurrency 4 and 300ms each, a 400ms deadline allows 4", mode, done)
		}
		if s := f.started.Load(); s > 12 {
			t.Errorf("mode %d: %d requests reached the server; after the deadline nothing new may start", mode, s)
		}
		f.drained(t, 300*time.Millisecond, "the overall deadline")
		f.noLeaks(t, c, base, "a scan that hit its deadline")
	}
}

func TestVerifyFailFast(t *testing.T) {
	f := newFleet(t)
	c := f.srv.Client()
	base := runtime.NumGoroutine()
	bad := f.url("a-broken", 30, 500)
	eps := []string{bad}
	for i := range 49 {
		eps = append(eps, f.url(fmt.Sprintf("b-%02d", i), 400, 200))
	}
	res, err, el := scanWithin(t, 10*time.Second, context.Background(), c, eps, scan.Options{Concurrency: 5, PerHost: 5 * time.Second, Mode: scan.FailFast})
	if !errors.Is(err, scan.ErrUnhealthy) || !strings.Contains(fmt.Sprint(err), bad) {
		t.Fatalf("FailFast with a 500 = %v; want an error wrapping ErrUnhealthy that names %s", err, bad)
	}
	if el > 200*time.Millisecond {
		t.Errorf("FailFast took %v; the failure came back after 30ms, so in-flight requests (400ms) must be cancelled, not waited for", el.Round(time.Millisecond))
	}
	m := checkShape(t, eps, res)
	if r := m[bad]; r.Status != 500 || r.Healthy {
		t.Errorf("%s: %+v; want Status 500, unhealthy", bad, r)
	}
	if s := f.started.Load(); s > 10 {
		t.Errorf("%d requests reached the server; FailFast must start nothing new after the first failure", s)
	}
	f.drained(t, 300*time.Millisecond, "FailFast")
	f.noLeaks(t, c, base, "a FailFast scan")

	// A timeout is a failure too.
	f2 := newFleet(t)
	c2 := f2.srv.Client()
	hung := f2.url("hung", 5000, 200)
	eps2 := []string{hung, f2.url("fine-1", 10, 200), f2.url("fine-2", 10, 200)}
	_, err, el = scanWithin(t, 10*time.Second, context.Background(), c2, eps2, scan.Options{Concurrency: 3, PerHost: 100 * time.Millisecond, Mode: scan.FailFast})
	if !errors.Is(err, context.DeadlineExceeded) || !strings.Contains(fmt.Sprint(err), hung) || el > 400*time.Millisecond {
		t.Errorf("FailFast with an endpoint past PerHost = %v after %v; want an error wrapping context.DeadlineExceeded that names %s, soon after 100ms", err, el.Round(time.Millisecond), hung)
	}

	// The same fleet in CollectAll mode: everything is scanned, and the 500 is just a result.
	f3 := newFleet(t)
	c3 := f3.srv.Client()
	base = runtime.NumGoroutine()
	eps3 := []string{f3.url("a-broken", 30, 500)}
	for i := range 19 {
		eps3 = append(eps3, f3.url(fmt.Sprintf("b-%02d", i), 20, 200))
	}
	res, err, _ = scanWithin(t, 10*time.Second, context.Background(), c3, eps3, scan.Options{Concurrency: 5, Mode: scan.CollectAll})
	m = checkShape(t, eps3, res)
	if err != nil || m[eps3[0]].Status != 500 || f3.started.Load() != 20 {
		t.Errorf("CollectAll with one 500: err %v, %d of 20 requests made; want nil and all 20", err, f3.started.Load())
	}
	f3.noLeaks(t, c3, base, "a CollectAll scan with no per-host limit")
}
GO

info "go test -race (your tests, the starter's tests, and the hidden tests)"
if ! go test -race -count=1 -timeout 180s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A12 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the package crashed under test (see above)."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE|\s+goroutine |\s+example\.com/scan\.)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "Scan keeps to its concurrency cap, times out hosts, honours the deadline, fails fast or collects all, sorts its results and leaks nothing."
