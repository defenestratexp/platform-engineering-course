#!/usr/bin/env bash
# Grades the resilient client in work/. Everything runs on a temporary copy, offline:
#   1. gofmt, go vet (vendored modules only, no network)
#   2. extra tests, written below, are added as an external test package (resilient_test).
#      They start local HTTP servers that fail, throttle, stall and recover on cue, record
#      the time, method, headers and body of every request, and check the client's
#      behaviour from the server's side: request counts, gaps between retries, rate, and
#      what the breaker lets through.
#   3. go test must pass (with the race detector when cgo is available)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade runs offline)."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=vendor

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$W/." "$T/"
cd "$T"
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(find . -name '*.go' -not -path './vendor/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package resilient_test

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"example.com/resilient"
)

type zzHit struct {
	t      time.Time
	method string
	path   string
	key    string
	hasKey bool
	body   string
}

// zzStep is what the server does for the n-th request (0-based) to a path.
type zzStep func(n int) (status int, retryAfter string, delay time.Duration)

type zzServer struct {
	*httptest.Server
	mu     sync.Mutex
	hits   []zzHit
	counts map[string]int
	script map[string]zzStep
}

func zzNew(t *testing.T, script map[string]zzStep) *zzServer {
	s := &zzServer{counts: map[string]int{}, script: script}
	s.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		s.mu.Lock()
		_, has := r.Header["Idempotency-Key"]
		s.hits = append(s.hits, zzHit{t: time.Now(), method: r.Method, path: r.URL.Path, key: r.Header.Get("Idempotency-Key"), hasKey: has, body: string(b)})
		n := s.counts[r.URL.Path]
		s.counts[r.URL.Path]++
		step := s.script[r.URL.Path]
		s.mu.Unlock()
		status, ra, delay := 200, "", time.Duration(0)
		if step != nil {
			status, ra, delay = step(n)
		}
		if delay > 0 {
			select {
			case <-time.After(delay):
			case <-r.Context().Done():
				return
			}
		}
		if ra != "" {
			w.Header().Set("Retry-After", ra)
		}
		w.WriteHeader(status)
		fmt.Fprintf(w, "%s %d", r.URL.Path, status)
	}))
	t.Cleanup(s.Close)
	return s
}

func (s *zzServer) hitsFor(path string) []zzHit {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []zzHit
	for _, h := range s.hits {
		if h.path == path {
			out = append(out, h)
		}
	}
	return out
}

func gaps(h []zzHit) []time.Duration {
	var g []time.Duration
	for i := 1; i < len(h); i++ {
		g = append(g, h[i].t.Sub(h[i-1].t))
	}
	return g
}

func always(status int) zzStep {
	return func(int) (int, string, time.Duration) { return status, "", 0 }
}

func seq(statuses ...int) zzStep {
	return func(n int) (int, string, time.Duration) {
		if n < len(statuses) {
			return statuses[n], "", 0
		}
		return statuses[len(statuses)-1], "", 0
	}
}

func zzCfg(url string) resilient.Config {
	return resilient.Config{
		BaseURL: url, RateLimit: 1000, Burst: 100, MaxAttempts: 4,
		BaseDelay: 100 * time.Millisecond, MaxDelay: time.Second,
		FailureThreshold: 100, Cooldown: 500 * time.Millisecond,
	}
}

func zzClient(t *testing.T, cfg resilient.Config) *resilient.Client {
	t.Helper()
	c, err := resilient.New(cfg)
	if err != nil || c == nil {
		t.Fatalf("New(%+v) = %v, %v; want a client", cfg, c, err)
	}
	return c
}

func TestZZConfigValidation(t *testing.T) {
	good := zzCfg("http://127.0.0.1:1")
	bad := map[string]func(*resilient.Config){
		"empty BaseURL":        func(c *resilient.Config) { c.BaseURL = "" },
		"RateLimit 0":          func(c *resilient.Config) { c.RateLimit = 0 },
		"Burst 0":              func(c *resilient.Config) { c.Burst = 0 },
		"MaxAttempts 0":        func(c *resilient.Config) { c.MaxAttempts = 0 },
		"BaseDelay 0":          func(c *resilient.Config) { c.BaseDelay = 0 },
		"MaxDelay < BaseDelay": func(c *resilient.Config) { c.MaxDelay = c.BaseDelay / 2 },
		"FailureThreshold 0":   func(c *resilient.Config) { c.FailureThreshold = 0 },
		"Cooldown 0":           func(c *resilient.Config) { c.Cooldown = 0 },
	}
	for name, mut := range bad {
		c := good
		mut(&c)
		if _, err := resilient.New(c); err == nil {
			t.Errorf("New with %s returned no error", name)
		}
	}
	zzClient(t, good)
}

func TestZZSuccess(t *testing.T) {
	s := zzNew(t, nil)
	c := zzClient(t, zzCfg(s.URL))
	r, err := c.Get(context.Background(), "/ok")
	if err != nil || r == nil || r.Status != 200 || string(r.Body) != "/ok 200" {
		t.Fatalf("GET /ok = %+v, %v; want status 200 and body %q", r, err, "/ok 200")
	}
	if n := len(s.hitsFor("/ok")); n != 1 {
		t.Fatalf("GET /ok reached the server %d times, want 1", n)
	}
}

func TestZZRetriesWithBackoff(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/flaky": seq(503, 502, 200)})
	c := zzClient(t, zzCfg(s.URL))
	r, err := c.Get(context.Background(), "/flaky")
	if err != nil || r.Status != 200 {
		t.Fatalf("GET /flaky (503, 502, then 200) = %+v, %v; want the 200", r, err)
	}
	h := s.hitsFor("/flaky")
	if len(h) != 3 {
		t.Fatalf("GET /flaky: %d requests, want 3", len(h))
	}
	g := gaps(h)
	// BaseDelay 100ms: first wait in [50ms, 100ms], second in [100ms, 200ms]
	if g[0] < 45*time.Millisecond || g[0] > 180*time.Millisecond {
		t.Errorf("wait before the 2nd attempt was %v, want between 50ms and 100ms (BaseDelay 100ms, jittered between d/2 and d)", g[0].Round(time.Millisecond))
	}
	if g[1] < 95*time.Millisecond || g[1] > 280*time.Millisecond {
		t.Errorf("wait before the 3rd attempt was %v, want between 100ms and 200ms (the delay doubles)", g[1].Round(time.Millisecond))
	}
}

func TestZZGivesUp(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/down": always(503), "/throttled": always(429)})
	cfg := zzCfg(s.URL)
	cfg.MaxAttempts, cfg.BaseDelay = 3, 20*time.Millisecond
	c := zzClient(t, cfg)
	for _, p := range []string{"/down", "/throttled"} {
		r, err := c.Get(context.Background(), p)
		if err == nil {
			t.Fatalf("GET %s (always failing) = %+v with no error; want an error after MaxAttempts", p, r)
		}
		if n := len(s.hitsFor(p)); n != 3 {
			t.Fatalf("GET %s: %d requests with MaxAttempts 3, want 3", p, n)
		}
	}
	if st := c.State(); st != "closed" {
		t.Fatalf("State() = %q after 6 failures with FailureThreshold 100, want closed", st)
	}
}

func TestZZNoRetryOn4xx(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/missing": always(404), "/bad": always(400), "/conflict": always(409)})
	c := zzClient(t, zzCfg(s.URL))
	for _, p := range []string{"/missing", "/bad", "/conflict"} {
		r, err := c.Get(context.Background(), p)
		if err != nil || r == nil || r.Status < 400 || r.Status > 499 {
			t.Fatalf("GET %s = %+v, %v; a 4xx (other than 429) is an answer: return it as a Response with a nil error", p, r, err)
		}
		if n := len(s.hitsFor(p)); n != 1 {
			t.Fatalf("GET %s: %d requests, want 1 (4xx is not retried)", p, n)
		}
	}
}

func TestZZRetryAfter(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/busy": func(n int) (int, string, time.Duration) {
		if n == 0 {
			return 503, "1", 0
		}
		return 200, "", 0
	}})
	cfg := zzCfg(s.URL)
	cfg.BaseDelay = 10 * time.Millisecond
	c := zzClient(t, cfg)
	if _, err := c.Get(context.Background(), "/busy"); err != nil {
		t.Fatalf("GET /busy: %v", err)
	}
	h := s.hitsFor("/busy")
	if len(h) != 2 {
		t.Fatalf("GET /busy: %d requests, want 2", len(h))
	}
	if g := gaps(h)[0]; g < 950*time.Millisecond {
		t.Fatalf("the server said Retry-After: 1, but the retry came %v later; wait at least that long", g.Round(time.Millisecond))
	}
}

func TestZZPostIdempotency(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/charge": always(503), "/orders": seq(503, 200), "/notes": always(201)})
	cfg := zzCfg(s.URL)
	cfg.BaseDelay = 10 * time.Millisecond
	c := zzClient(t, cfg)

	if _, err := c.Post(context.Background(), "/charge", []byte(`{"amount":100}`), ""); err == nil {
		t.Fatalf("POST /charge without a key got 503 and returned no error")
	}
	if h := s.hitsFor("/charge"); len(h) != 1 {
		t.Fatalf("POST /charge without an idempotency key was sent %d times; a POST without a key must never be retried", len(h))
	} else if h[0].hasKey {
		t.Fatalf("POST /charge without a key carried an Idempotency-Key header")
	}

	body := `{"sku":"ABC-123","qty":2}`
	r, err := c.Post(context.Background(), "/orders", []byte(body), "order-7f3a")
	if err != nil || r.Status != 200 {
		t.Fatalf("POST /orders with a key (503, then 200) = %+v, %v; want the 200", r, err)
	}
	h := s.hitsFor("/orders")
	if len(h) != 2 {
		t.Fatalf("POST /orders with a key: %d requests, want 2 (retried once)", len(h))
	}
	for i, x := range h {
		if x.method != http.MethodPost || x.key != "order-7f3a" || x.body != body {
			t.Fatalf("POST /orders attempt %d: method %s, Idempotency-Key %q, body %q; want POST, %q and the same body on every attempt", i+1, x.method, x.key, x.body, "order-7f3a")
		}
	}

	r, err = c.Post(context.Background(), "/notes", []byte("hello"), "")
	if err != nil || r.Status != 201 {
		t.Fatalf("POST /notes = %+v, %v; want 201", r, err)
	}
	if h := s.hitsFor("/notes"); len(h) != 1 || h[0].body != "hello" || h[0].hasKey {
		t.Fatalf("POST /notes: want exactly one request with body \"hello\" and no Idempotency-Key header, got %+v", h)
	}
}

func TestZZBreakerOpensAndRecovers(t *testing.T) {
	var failing atomic.Bool
	failing.Store(true)
	s := zzNew(t, map[string]zzStep{"/b": func(int) (int, string, time.Duration) {
		if failing.Load() {
			return 500, "", 0
		}
		return 200, "", 0
	}})
	cfg := zzCfg(s.URL)
	cfg.MaxAttempts, cfg.FailureThreshold, cfg.Cooldown = 1, 3, 400*time.Millisecond
	c := zzClient(t, cfg)
	ctx := context.Background()
	for i := range 3 {
		if _, err := c.Get(ctx, "/b"); err == nil {
			t.Fatalf("GET /b #%d: server returned 500, want an error", i+1)
		}
	}
	if st := c.State(); st != "open" {
		t.Fatalf("State() = %q after 3 consecutive failures with FailureThreshold 3, want open", st)
	}
	start := time.Now()
	_, err := c.Get(ctx, "/b")
	if !errors.Is(err, resilient.ErrCircuitOpen) {
		t.Fatalf("GET /b with the breaker open: err = %v, want one that wraps ErrCircuitOpen", err)
	}
	if el := time.Since(start); el > 50*time.Millisecond {
		t.Fatalf("an open breaker took %v to refuse a call; it must fail fast", el)
	}
	if n := len(s.hitsFor("/b")); n != 3 {
		t.Fatalf("with the breaker open, the server still got a request (%d total, want 3)", n)
	}

	time.Sleep(600 * time.Millisecond) // Cooldown 400ms plus up to 25% jitter, plus slack
	if st := c.State(); st != "half-open" {
		t.Fatalf("State() = %q once Cooldown has passed, want half-open", st)
	}
	failing.Store(false)
	if r, err := c.Get(ctx, "/b"); err != nil || r.Status != 200 {
		t.Fatalf("half-open trial against a healthy server = %+v, %v; want 200", r, err)
	}
	if st := c.State(); st != "closed" {
		t.Fatalf("State() = %q after a successful trial, want closed", st)
	}

	failing.Store(true)
	for range 3 {
		c.Get(ctx, "/b")
	}
	time.Sleep(600 * time.Millisecond)
	before := len(s.hitsFor("/b"))
	if _, err := c.Get(ctx, "/b"); err == nil {
		t.Fatalf("half-open trial against a failing server returned no error")
	}
	if n := len(s.hitsFor("/b")) - before; n != 1 {
		t.Fatalf("the half-open trial sent %d requests, want exactly 1", n)
	}
	if st := c.State(); st != "open" {
		t.Fatalf("State() = %q after a failed trial, want open again", st)
	}
	before = len(s.hitsFor("/b"))
	if _, err := c.Get(ctx, "/b"); !errors.Is(err, resilient.ErrCircuitOpen) || len(s.hitsFor("/b")) != before {
		t.Fatalf("right after a failed trial the breaker must refuse calls without sending them (err = %v)", err)
	}
}

func TestZZHalfOpenSingleTrial(t *testing.T) {
	var slow atomic.Bool
	s := zzNew(t, map[string]zzStep{"/h": func(int) (int, string, time.Duration) {
		if slow.Load() {
			return 200, "", 300 * time.Millisecond
		}
		return 503, "", 0
	}})
	cfg := zzCfg(s.URL)
	cfg.MaxAttempts, cfg.FailureThreshold, cfg.Cooldown = 1, 1, 300*time.Millisecond
	c := zzClient(t, cfg)
	c.Get(context.Background(), "/h")
	time.Sleep(500 * time.Millisecond)
	slow.Store(true)
	var wg sync.WaitGroup
	var ok, refused atomic.Int64
	for range 5 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := c.Get(context.Background(), "/h")
			switch {
			case err == nil:
				ok.Add(1)
			case errors.Is(err, resilient.ErrCircuitOpen):
				refused.Add(1)
			}
		}()
	}
	wg.Wait()
	if n := len(s.hitsFor("/h")); n != 2 {
		t.Fatalf("5 concurrent calls while half-open sent %d trial requests, want exactly 1", n-1)
	}
	if ok.Load() != 1 || refused.Load() != 4 {
		t.Fatalf("5 concurrent calls while half-open: %d succeeded, %d refused with ErrCircuitOpen; want 1 and 4", ok.Load(), refused.Load())
	}
}

func TestZZBreakerStopsRetries(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/s": always(503)})
	cfg := zzCfg(s.URL)
	cfg.MaxAttempts, cfg.FailureThreshold, cfg.BaseDelay = 5, 2, 10*time.Millisecond
	c := zzClient(t, cfg)
	_, err := c.Get(context.Background(), "/s")
	if n := len(s.hitsFor("/s")); n != 2 {
		t.Fatalf("FailureThreshold 2, MaxAttempts 5: %d requests; the breaker should open after 2 and stop the retries", n)
	}
	if !errors.Is(err, resilient.ErrCircuitOpen) {
		t.Fatalf("a call whose retries were cut short by the breaker must return an error wrapping ErrCircuitOpen, got %v", err)
	}
}

func TestZZRateLimit(t *testing.T) {
	s := zzNew(t, nil)
	cfg := zzCfg(s.URL)
	cfg.RateLimit, cfg.Burst = 20, 5
	c := zzClient(t, cfg)
	var wg sync.WaitGroup
	for range 10 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 4 {
				if _, err := c.Get(context.Background(), "/r"); err != nil {
					t.Errorf("GET /r: %v", err)
				}
			}
		}()
	}
	wg.Wait()
	h := s.hitsFor("/r")
	if len(h) != 40 {
		t.Fatalf("40 GETs reached the server %d times", len(h))
	}
	sort.Slice(h, func(i, j int) bool { return h[i].t.Before(h[j].t) })
	if span := h[len(h)-1].t.Sub(h[0].t); span < 1600*time.Millisecond {
		t.Fatalf("40 requests at 20/s with burst 5 took %v; they should take about 1.75s", span.Round(time.Millisecond))
	}
	for i := range h {
		n := 0
		for j := i; j < len(h) && h[j].t.Sub(h[i].t) < 500*time.Millisecond; j++ {
			n++
		}
		if n > 16 {
			t.Fatalf("%d requests arrived within 500ms; at 20/s with burst 5 the most is about 15", n)
		}
	}
}

func TestZZRetriesAreRateLimited(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/rl": seq(503, 503, 200)})
	cfg := zzCfg(s.URL)
	cfg.RateLimit, cfg.Burst, cfg.BaseDelay, cfg.MaxDelay = 10, 1, time.Millisecond, 2*time.Millisecond
	c := zzClient(t, cfg)
	if _, err := c.Get(context.Background(), "/rl"); err != nil {
		t.Fatalf("GET /rl: %v", err)
	}
	for i, g := range gaps(s.hitsFor("/rl")) {
		if g < 85*time.Millisecond {
			t.Fatalf("retry %d came %v after the previous attempt; at 10 requests/s every attempt, retries included, waits for the rate limiter (100ms)", i+1, g.Round(time.Millisecond))
		}
	}
}

func TestZZJitter(t *testing.T) {
	script := map[string]zzStep{}
	for i := range 8 {
		script[fmt.Sprintf("/j%d", i)] = always(503)
	}
	s := zzNew(t, script)
	var wg sync.WaitGroup
	for i := range 8 {
		cfg := zzCfg(s.URL)
		cfg.MaxAttempts, cfg.BaseDelay = 2, 200*time.Millisecond
		c := zzClient(t, cfg)
		wg.Add(1)
		go func() {
			defer wg.Done()
			c.Get(context.Background(), fmt.Sprintf("/j%d", i))
		}()
	}
	wg.Wait()
	buckets := map[int64]bool{}
	var seen []string
	for i := range 8 {
		g := gaps(s.hitsFor(fmt.Sprintf("/j%d", i)))
		if len(g) != 1 {
			t.Fatalf("client %d: %d gaps, want 1 (MaxAttempts 2)", i, len(g))
		}
		if g[0] < 95*time.Millisecond || g[0] > 280*time.Millisecond {
			t.Fatalf("client %d waited %v before retrying, want between 100ms and 200ms", i, g[0].Round(time.Millisecond))
		}
		buckets[g[0].Milliseconds()/5] = true
		seen = append(seen, g[0].Round(time.Millisecond).String())
	}
	if len(buckets) < 3 {
		t.Fatalf("8 clients that failed together all retried after nearly the same delay (%s); add random jitter so they spread out", strings.Join(seen, ", "))
	}
}

func TestZZContext(t *testing.T) {
	s := zzNew(t, map[string]zzStep{"/c": always(503)})
	cfg := zzCfg(s.URL)
	cfg.MaxAttempts, cfg.BaseDelay, cfg.MaxDelay = 5, 2*time.Second, 5*time.Second
	c := zzClient(t, cfg)
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
	defer cancel()
	start := time.Now()
	_, err := c.Get(ctx, "/c")
	if el := time.Since(start); el > 600*time.Millisecond {
		t.Fatalf("Get with a 150ms deadline returned after %v; the backoff wait must watch ctx", el.Round(time.Millisecond))
	}
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("Get past its deadline: err = %v, want one wrapping context.DeadlineExceeded", err)
	}

	cfg = zzCfg(s.URL)
	cfg.RateLimit, cfg.Burst = 0.5, 1
	c = zzClient(t, cfg)
	c.Get(context.Background(), "/ok")
	ctx2, cancel2 := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancel2()
	start = time.Now()
	if _, err := c.Get(ctx2, "/ok"); err == nil {
		t.Fatalf("a call that would wait 2s for the rate limiter returned no error under a 200ms deadline")
	}
	if el := time.Since(start); el > 600*time.Millisecond {
		t.Fatalf("a call stuck behind the rate limiter ignored its 200ms deadline (returned after %v)", el.Round(time.Millisecond))
	}
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
info "go test $race (your tests and the verify cases; about 10 seconds)"
if ! go test $race -count=1 -timeout 120s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the client rate limits, backs off with jitter, respects Retry-After, never blindly retries a POST, and its breaker opens, refuses and recovers."
