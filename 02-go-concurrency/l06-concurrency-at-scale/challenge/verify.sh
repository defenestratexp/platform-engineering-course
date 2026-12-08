#!/usr/bin/env bash
# Grades the collector module in work/. Everything runs on a temporary copy, so your files
# are never changed:
#   1. the starter's collector_test.go is put back (put your own tests in other files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. hidden tests, written below as an external test package (collector_test), use only
#      the exported API. They hang, crash and panic wards and time the restarts; race
#      replicas with known latencies and check who won, who was cancelled and why; and
#      record the exact moment of every rate-limiter grant and check every sliding window.
#      Every test compares runtime.NumGoroutine() before and after
#   4. go test -race must pass three times in a row (-count=3), because a concurrency bug
#      that passes once has not been shown to be gone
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
cp "$DRILL_DIR/starter/collector_test.go" "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n "${2:-25}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/src/zz_verify_test.go" <<'GO'
package collector_test

import (
	"context"
	"errors"
	"fmt"
	"math/rand/v2"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"example.com/collector"
)

type ctxKey struct{}

func baseCtx() context.Context { return context.WithValue(context.Background(), ctxKey{}, "trace-7") }

// slack is the scheduling margin allowed on every "within" timing check.
const slack = 60 * time.Millisecond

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

func noLeaks(t *testing.T, base int, what string) {
	t.Helper()
	deadline := time.Now().Add(time.Second)
	n := runtime.NumGoroutine()
	for n > base && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
		n = runtime.NumGoroutine()
	}
	if n > base {
		buf := make([]byte, 1<<20)
		buf = buf[:runtime.Stack(buf, true)]
		var keep []string
		for _, g := range strings.Split(string(buf), "\n\n") {
			if strings.Contains(g, "example.com/collector") && !strings.Contains(g, "testing.tRunner") {
				keep = append(keep, g)
			}
		}
		if len(keep) > 4 {
			keep = keep[:4]
		}
		t.Errorf("%s: %d goroutine(s) were still running a second after it returned. Some of them:\n%s", what, n-base, strings.Join(keep, "\n\n"))
	}
}

// sleepCtx waits d or until ctx is done, and reports whether the full d passed.
func sleepCtx(ctx context.Context, d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-t.C:
		return true
	case <-ctx.Done():
		return false
	}
}

func ms(d time.Duration) string { return d.Round(time.Millisecond).String() }

// ---------------------------------------------------------------- Supervise ----

// instances records every instance of a ward.
type instances struct {
	mu      sync.Mutex
	starts  []time.Time
	causes  map[int]error
	running atomic.Int64
	noValue atomic.Int64
	ret     map[int]time.Time
}

func newInstances() *instances {
	return &instances{causes: map[int]error{}, ret: map[int]time.Time{}}
}

// ward wraps body, which gets the instance number (1, 2, ...).
func (in *instances) ward(body func(ctx context.Context, pulse func(), n int) error) collector.Ward {
	return func(ctx context.Context, pulse func()) error {
		in.mu.Lock()
		in.starts = append(in.starts, time.Now())
		n := len(in.starts)
		in.mu.Unlock()
		in.running.Add(1)
		if ctx.Value(ctxKey{}) != "trace-7" {
			in.noValue.Add(1)
		}
		defer func() {
			in.running.Add(-1)
			in.mu.Lock()
			in.ret[n] = time.Now()
			if ctx.Err() != nil {
				in.causes[n] = context.Cause(ctx)
			}
			in.mu.Unlock()
		}()
		return body(ctx, pulse, n)
	}
}

func (in *instances) count() int {
	in.mu.Lock()
	defer in.mu.Unlock()
	return len(in.starts)
}

func (in *instances) start(n int) time.Time {
	in.mu.Lock()
	defer in.mu.Unlock()
	return in.starts[n-1]
}

func (in *instances) cause(n int) error {
	in.mu.Lock()
	defer in.mu.Unlock()
	return in.causes[n]
}

func (in *instances) checkAfterReturn(t *testing.T, what string) {
	t.Helper()
	if n := in.running.Load(); n != 0 {
		t.Errorf("%s: %d ward instance(s) were still running when Supervise returned; it must wait for every instance it started", what, n)
	}
	if n := in.noValue.Load(); n > 0 {
		t.Errorf("%s: %d ward instance(s) got a context without the caller's value; derive each instance's context from Supervise's ctx", what, n)
	}
}

type restartLog struct {
	mu      sync.Mutex
	n       []int
	reasons []error
}

func (r *restartLog) hook(n int, reason error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.n = append(r.n, n)
	r.reasons = append(r.reasons, reason)
}

func TestVerifySuperviseHealthyWard(t *testing.T) {
	base := runtime.NumGoroutine()
	in := newInstances()
	var rl restartLog
	p := collector.Policy{Timeout: 80 * time.Millisecond, MaxRestarts: 3, OnRestart: rl.hook}
	var err error
	within(t, 5*time.Second, "Supervise with a healthy ward", func() {
		err = collector.Supervise(baseCtx(), p, in.ward(func(ctx context.Context, pulse func(), _ int) error {
			for range 30 { // 600ms of work, pulsing every 20ms
				pulse()
				if !sleepCtx(ctx, 20*time.Millisecond) {
					return context.Cause(ctx)
				}
			}
			return nil
		}))
	})
	if err != nil {
		t.Fatalf("Supervise = %v; want nil when the ward finishes", err)
	}
	if c := in.count(); c != 1 || len(rl.n) != 0 {
		t.Errorf("a ward pulsing every 20ms with an 80ms timeout was started %d times (restarts %v); want once, never restarted", c, rl.n)
	}
	in.checkAfterReturn(t, "healthy ward")
	noLeaks(t, base, "Supervise with a healthy ward")
}

func TestVerifySuperviseReplacesAHungWard(t *testing.T) {
	base := runtime.NumGoroutine()
	in := newInstances()
	var rl restartLog
	var lastPulse atomic.Int64
	timeout := 100 * time.Millisecond
	p := collector.Policy{Timeout: timeout, MaxRestarts: 3, OnRestart: rl.hook}
	var err error
	within(t, 5*time.Second, "Supervise with a ward that hangs", func() {
		err = collector.Supervise(baseCtx(), p, in.ward(func(ctx context.Context, pulse func(), n int) error {
			if n == 1 {
				for range 5 { // pulse for 100ms, then hang
					pulse()
					lastPulse.Store(time.Now().UnixNano())
					sleepCtx(ctx, 20*time.Millisecond)
				}
				<-ctx.Done()
				time.Sleep(150 * time.Millisecond) // slow to shut down
				return context.Cause(ctx)
			}
			pulse()
			sleepCtx(ctx, 50*time.Millisecond)
			return nil
		}))
	})
	if err != nil {
		t.Fatalf("Supervise = %v; want nil once the second instance finishes", err)
	}
	if c := in.count(); c != 2 {
		t.Fatalf("the ward was started %d times; want 2 (one hang, one replacement)", c)
	}
	gap := in.start(2).Sub(time.Unix(0, lastPulse.Load()))
	if gap < timeout-5*time.Millisecond || gap > timeout+slack {
		t.Errorf("the replacement started %v after the hung instance's last pulse; want between %v and %v (it must not wait for the hung instance to return)", ms(gap), timeout, timeout+slack)
	}
	if c := in.cause(1); !errors.Is(c, collector.ErrNoHeartbeat) {
		t.Errorf("the hung instance's context.Cause = %v; want an error wrapping ErrNoHeartbeat", c)
	}
	if len(rl.n) != 1 || rl.n[0] != 1 || !errors.Is(rl.reasons[0], collector.ErrNoHeartbeat) {
		t.Errorf("OnRestart calls = %v %v; want one call, restart 1, reason wrapping ErrNoHeartbeat", rl.n, rl.reasons)
	}
	in.checkAfterReturn(t, "hung ward")
	noLeaks(t, base, "Supervise with a hung ward")
}

func TestVerifySuperviseIgnoresStalePulses(t *testing.T) {
	base := runtime.NumGoroutine()
	in := newInstances()
	timeout := 80 * time.Millisecond
	p := collector.Policy{Timeout: timeout, MaxRestarts: 5}
	var err error
	within(t, 5*time.Second, "Supervise with a zombie ward", func() {
		err = collector.Supervise(baseCtx(), p, in.ward(func(ctx context.Context, pulse func(), n int) error {
			switch n {
			case 1: // never pulses; once replaced, it keeps pulsing for 250ms before returning
				<-ctx.Done()
				for range 25 {
					pulse()
					time.Sleep(10 * time.Millisecond)
				}
				return context.Cause(ctx)
			case 2: // hangs from the start
				<-ctx.Done()
				return context.Cause(ctx)
			}
			return nil
		}))
	})
	if err != nil {
		t.Fatalf("Supervise = %v; want nil once the third instance finishes", err)
	}
	if c := in.count(); c != 3 {
		t.Fatalf("the ward was started %d times; want 3", c)
	}
	gap := in.start(3).Sub(in.start(2))
	if gap < timeout-5*time.Millisecond || gap > timeout+slack {
		t.Errorf("instance 2 never pulsed but was replaced after %v; want %v to %v. Pulses from the replaced instance 1 must not count for instance 2", ms(gap), timeout, timeout+slack)
	}
	in.checkAfterReturn(t, "zombie ward")
	noLeaks(t, base, "Supervise with a zombie ward")
}

func TestVerifySuperviseCrashesAndPanics(t *testing.T) {
	base := runtime.NumGoroutine()
	in := newInstances()
	var rl restartLog
	boom1 := errors.New("scrape: connection refused")
	boom3 := errors.New("scrape: certificate expired")
	p := collector.Policy{Timeout: time.Second, MaxRestarts: 2, OnRestart: rl.hook}
	var err error
	start := time.Now()
	within(t, 5*time.Second, "Supervise with a crashing ward", func() {
		err = collector.Supervise(baseCtx(), p, in.ward(func(ctx context.Context, pulse func(), n int) error {
			switch n {
			case 1:
				return boom1
			case 2:
				panic("bad input: line 7")
			}
			return boom3
		}))
	})
	el := time.Since(start)
	var gu *collector.GaveUpError
	if !errors.As(err, &gu) || !errors.Is(err, collector.ErrGaveUp) || !errors.Is(err, boom3) {
		t.Fatalf("Supervise = %v; want a *GaveUpError wrapping ErrGaveUp and the last failure", err)
	}
	if gu.Restarts != 2 || in.count() != 3 {
		t.Errorf("gave up after %d restarts with %d instances started; want 2 restarts, 3 instances", gu.Restarts, in.count())
	}
	if el > 3*slack {
		t.Errorf("three instantly failing instances took %v; a failed ward is restarted at once, not after the heartbeat timeout", ms(el))
	}
	var pe *collector.PanicError
	if len(rl.n) != 2 || !slices.Equal(rl.n, []int{1, 2}) || !errors.Is(rl.reasons[0], boom1) || !errors.As(rl.reasons[1], &pe) {
		t.Fatalf("OnRestart calls = %v %v; want restart 1 with the first error, restart 2 with a *PanicError", rl.n, rl.reasons)
	}
	if fmt.Sprint(pe.Value) != "bad input: line 7" {
		t.Errorf("PanicError.Value = %v; want the value the ward panicked with", pe.Value)
	}
	in.checkAfterReturn(t, "crashing ward")
	noLeaks(t, base, "Supervise with a crashing ward")
}

func TestVerifySuperviseGivesUpOnHangs(t *testing.T) {
	base := runtime.NumGoroutine()
	in := newInstances()
	timeout := 50 * time.Millisecond
	p := collector.Policy{Timeout: timeout, MaxRestarts: 3}
	var err error
	start := time.Now()
	within(t, 5*time.Second, "Supervise with a ward that always hangs", func() {
		err = collector.Supervise(baseCtx(), p, in.ward(func(ctx context.Context, pulse func(), n int) error {
			<-ctx.Done()
			return context.Cause(ctx)
		}))
	})
	el := time.Since(start)
	if !errors.Is(err, collector.ErrGaveUp) || !errors.Is(err, collector.ErrNoHeartbeat) {
		t.Fatalf("Supervise = %v; want an error wrapping ErrGaveUp and ErrNoHeartbeat", err)
	}
	if c := in.count(); c != 4 {
		t.Errorf("MaxRestarts 3: the ward was started %d times; want 4", c)
	}
	if want := 4 * timeout; el < want-5*time.Millisecond || el > want+2*slack {
		t.Errorf("four hangs with a %v timeout took %v; want about %v", timeout, ms(el), want)
	}
	in.checkAfterReturn(t, "always-hung ward")
	noLeaks(t, base, "Supervise giving up")
}

func TestVerifySuperviseStopsWhenCancelled(t *testing.T) {
	base := runtime.NumGoroutine()
	in := newInstances()
	why := errors.New("collector shutting down: SIGTERM")
	ctx, cancel := context.WithCancelCause(baseCtx())
	defer cancel(nil)
	go func() {
		time.Sleep(150 * time.Millisecond)
		cancel(why)
	}()
	var err error
	within(t, 5*time.Second, "Supervise after cancel", func() {
		err = collector.Supervise(ctx, collector.Policy{Timeout: 80 * time.Millisecond, MaxRestarts: 3}, in.ward(func(ctx context.Context, pulse func(), _ int) error {
			for {
				pulse()
				if !sleepCtx(ctx, 20*time.Millisecond) {
					return context.Cause(ctx)
				}
			}
		}))
	})
	if !errors.Is(err, why) {
		t.Fatalf("Supervise = %v; want context.Cause(ctx) (%v)", err, why)
	}
	if c := in.cause(1); !errors.Is(c, why) {
		t.Errorf("the ward's context.Cause = %v; want the caller's cause", c)
	}
	in.mu.Lock()
	returned := !in.ret[1].IsZero()
	in.mu.Unlock()
	if !returned {
		t.Errorf("the ward had not returned when Supervise did")
	}
	in.checkAfterReturn(t, "cancelled supervisor")
	noLeaks(t, base, "Supervise after cancel")

	// Already cancelled: no instance, or one that is cancelled at once; either way, fast.
	in2 := newInstances()
	start := time.Now()
	within(t, time.Second, "Supervise with a cancelled context", func() {
		err = collector.Supervise(ctx, collector.Policy{Timeout: time.Second}, in2.ward(func(ctx context.Context, pulse func(), _ int) error {
			<-ctx.Done()
			return context.Cause(ctx)
		}))
	})
	if !errors.Is(err, why) || time.Since(start) > 100*time.Millisecond {
		t.Errorf("Supervise with an already-cancelled context = %v after %v; want its cause, within 100ms", err, ms(time.Since(start)))
	}
}

// -------------------------------------------------------------------- Hedge ----

// replicas fakes a set of replicas: latency[i] and errs[i] decide how replica i answers.
type replicas struct {
	latency []time.Duration
	errs    []error
	t0      time.Time
	mu      sync.Mutex
	started map[int]time.Duration // since t0
	causes  map[int]error
	running atomic.Int64
	noValue atomic.Int64
}

func newReplicas(latency []time.Duration, errs []error) *replicas {
	if errs == nil {
		errs = make([]error, len(latency))
	}
	return &replicas{latency: latency, errs: errs, t0: time.Now(), started: map[int]time.Duration{}, causes: map[int]error{}}
}

func (r *replicas) fetch(ctx context.Context, i int) (string, error) {
	r.running.Add(1)
	defer r.running.Add(-1)
	r.mu.Lock()
	r.started[i] = time.Since(r.t0)
	r.mu.Unlock()
	if ctx.Value(ctxKey{}) != "trace-7" {
		r.noValue.Add(1)
	}
	if !sleepCtx(ctx, r.latency[i]) {
		r.mu.Lock()
		r.causes[i] = context.Cause(ctx)
		r.mu.Unlock()
		return "", context.Cause(ctx)
	}
	if r.errs[i] != nil {
		return "", r.errs[i]
	}
	return fmt.Sprintf("r%d", i), nil
}

func (r *replicas) startedSet() []int {
	r.mu.Lock()
	defer r.mu.Unlock()
	var s []int
	for i := range r.started {
		s = append(s, i)
	}
	slices.Sort(s)
	return s
}

func (r *replicas) cause(i int) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.causes[i]
}

func (r *replicas) startAt(i int) time.Duration {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.started[i]
}

func (r *replicas) check(t *testing.T, what string) {
	t.Helper()
	if n := r.running.Load(); n != 0 {
		t.Errorf("%s: %d fetch(es) were still running when Hedge returned; cancel the losers, then wait for them", what, n)
	}
	if n := r.noValue.Load(); n != 0 {
		t.Errorf("%s: %d fetch(es) got a context without the caller's value; derive it from Hedge's ctx", what, n)
	}
}

func hedge(t *testing.T, ctx context.Context, r *replicas, delay time.Duration) (v string, i int, err error, el time.Duration) {
	t.Helper()
	r.t0 = time.Now()
	within(t, 5*time.Second, "Hedge", func() { v, i, err = collector.Hedge(ctx, len(r.latency), delay, r.fetch) })
	return v, i, err, time.Since(r.t0)
}

func TestVerifyHedgeFastestWins(t *testing.T) {
	base := runtime.NumGoroutine()
	r := newReplicas([]time.Duration{300 * time.Millisecond, 40 * time.Millisecond, 200 * time.Millisecond, 2 * time.Second, 80 * time.Millisecond}, nil)
	v, i, err, el := hedge(t, baseCtx(), r, 0)
	if err != nil || v != "r1" || i != 1 {
		t.Fatalf("Hedge = %q, %d, %v; want \"r1\" from replica 1 (the fastest)", v, i, err)
	}
	if el > 40*time.Millisecond+slack {
		t.Errorf("Hedge returned after %v; the winner answered at 40ms (want under %v)", ms(el), 40*time.Millisecond+slack)
	}
	if s := r.startedSet(); len(s) != 5 {
		t.Errorf("with delay 0, replicas %v were started; want all 5 at once", s)
	}
	for _, j := range []int{0, 2, 3, 4} {
		if c := r.cause(j); !errors.Is(c, collector.ErrLostRace) {
			t.Errorf("losing replica %d: context.Cause = %v; want ErrLostRace", j, c)
		}
	}
	r.check(t, "fastest wins")
	noLeaks(t, base, "Hedge, fastest wins")
}

func TestVerifyHedgeFailures(t *testing.T) {
	base := runtime.NumGoroutine()
	e := []error{errors.New("503 from replica 0"), errors.New("connection reset by replica 1"), errors.New("timeout at replica 2")}
	r := newReplicas([]time.Duration{10 * time.Millisecond, 30 * time.Millisecond, 60 * time.Millisecond}, e)
	v, i, err, el := hedge(t, baseCtx(), r, 0)
	if err == nil || i != -1 || v != "" {
		t.Fatalf("Hedge with every replica failing = %q, %d, %v; want an error and replica -1", v, i, err)
	}
	for _, want := range e {
		if !errors.Is(err, want) {
			t.Errorf("Hedge's error %q does not wrap %q; join every replica's error", err, want)
		}
	}
	var re *collector.ReplicaError
	if !errors.As(err, &re) {
		t.Errorf("Hedge's error has no *ReplicaError in it")
	}
	if el < 60*time.Millisecond || el > 60*time.Millisecond+slack {
		t.Errorf("Hedge returned after %v; the last replica failed at 60ms", ms(el))
	}
	r.check(t, "all fail")

	// Two fail fast, the third succeeds: that's a success.
	r = newReplicas([]time.Duration{5 * time.Millisecond, 5 * time.Millisecond, 50 * time.Millisecond}, []error{e[0], e[1], nil})
	v, i, err, _ = hedge(t, baseCtx(), r, 0)
	if err != nil || i != 2 || v != "r2" {
		t.Errorf("Hedge with replicas 0 and 1 failing = %q, %d, %v; want \"r2\" from replica 2", v, i, err)
	}
	r.check(t, "two fail, one succeeds")
	noLeaks(t, base, "Hedge with failures")
}

func TestVerifyHedgeDelay(t *testing.T) {
	base := runtime.NumGoroutine()
	delay := 60 * time.Millisecond

	// The first replica answers before the hedge delay: nobody else is asked.
	r := newReplicas([]time.Duration{20 * time.Millisecond, time.Millisecond, time.Millisecond}, nil)
	v, i, err, _ := hedge(t, baseCtx(), r, delay)
	if err != nil || i != 0 || v != "r0" {
		t.Fatalf("Hedge = %q, %d, %v; want \"r0\"", v, i, err)
	}
	if s := r.startedSet(); !slices.Equal(s, []int{0}) {
		t.Errorf("replica 0 answered in 20ms with a 60ms hedge delay, but replicas %v were started; want only [0]", s)
	}

	// The first replica is slow: the second is asked after the delay, and wins.
	r = newReplicas([]time.Duration{500 * time.Millisecond, 20 * time.Millisecond, time.Millisecond}, nil)
	v, i, err, el := hedge(t, baseCtx(), r, delay)
	if err != nil || i != 1 || v != "r1" {
		t.Fatalf("Hedge = %q, %d, %v; want \"r1\" (asked after the delay, answers in 20ms)", v, i, err)
	}
	if s := r.startedSet(); !slices.Equal(s, []int{0, 1}) {
		t.Errorf("replicas %v were started; want [0 1] (replica 1 answered before a second delay passed)", s)
	}
	if st := r.startAt(1); st < delay-5*time.Millisecond || st > delay+slack {
		t.Errorf("replica 1 started at %v; want after the %v hedge delay", ms(st), delay)
	}
	if el > 80*time.Millisecond+slack {
		t.Errorf("Hedge returned after %v; want about 80ms", ms(el))
	}
	if c := r.cause(0); !errors.Is(c, collector.ErrLostRace) {
		t.Errorf("slow replica 0: context.Cause = %v; want ErrLostRace", c)
	}
	r.check(t, "hedge delay")

	// The first replica fails fast: the next is asked at once, not after the delay.
	r = newReplicas([]time.Duration{10 * time.Millisecond, 10 * time.Millisecond, time.Millisecond}, []error{errors.New("503"), nil, nil})
	v, i, err, _ = hedge(t, baseCtx(), r, delay)
	if err != nil || i != 1 || v != "r1" {
		t.Fatalf("Hedge = %q, %d, %v; want \"r1\"", v, i, err)
	}
	if st := r.startAt(1); st > 10*time.Millisecond+30*time.Millisecond {
		t.Errorf("replica 0 failed at 10ms but replica 1 started at %v; a failure starts the next replica at once", ms(st))
	}
	r.check(t, "failover")
	noLeaks(t, base, "Hedge with a delay")
}

func TestVerifyHedgeCancel(t *testing.T) {
	base := runtime.NumGoroutine()
	why := errors.New("poll interval over")
	ctx, cancel := context.WithCancelCause(baseCtx())
	go func() {
		time.Sleep(50 * time.Millisecond)
		cancel(why)
	}()
	r := newReplicas([]time.Duration{2 * time.Second, 2 * time.Second, 2 * time.Second}, nil)
	_, i, err, el := hedge(t, ctx, r, 0)
	if !errors.Is(err, why) || i != -1 {
		t.Fatalf("Hedge cancelled by the caller = %d, %v; want -1 and context.Cause(ctx)", i, err)
	}
	if el > 50*time.Millisecond+slack {
		t.Errorf("Hedge returned %v after starting; it was cancelled at 50ms", ms(el))
	}
	for j := range 3 {
		if c := r.cause(j); !errors.Is(c, why) {
			t.Errorf("replica %d: context.Cause = %v; want the caller's cause", j, c)
		}
	}
	r.check(t, "cancelled")

	r = newReplicas([]time.Duration{time.Millisecond}, nil)
	_, _, err, _ = hedge(t, ctx, r, 0)
	if !errors.Is(err, why) || len(r.startedSet()) != 0 {
		t.Errorf("Hedge with an already-cancelled context = %v, %d fetch(es); want its cause and no fetch", err, len(r.startedSet()))
	}
	noLeaks(t, base, "Hedge cancelled")
}

func TestVerifyHedgeStress(t *testing.T) {
	base := runtime.NumGoroutine()
	var wg sync.WaitGroup
	var bad atomic.Int64
	var msg atomic.Value
	for range 200 {
		wg.Go(func() {
			n := 1 + rand.IntN(5)
			lat := make([]time.Duration, n)
			errs := make([]error, n)
			anyOK := false
			for i := range n {
				lat[i] = time.Duration(rand.IntN(20)) * time.Millisecond
				if rand.IntN(3) == 0 {
					errs[i] = fmt.Errorf("replica %d failed", i)
				} else {
					anyOK = true
				}
			}
			r := newReplicas(lat, errs)
			delay := time.Duration(rand.IntN(3)) * 5 * time.Millisecond
			v, i, err := collector.Hedge(baseCtx(), n, delay, r.fetch)
			ok := (err == nil) == anyOK && r.running.Load() == 0
			if err == nil {
				ok = ok && i >= 0 && i < n && errs[i] == nil && v == fmt.Sprintf("r%d", i)
			}
			if !ok {
				bad.Add(1)
				msg.Store(fmt.Sprintf("n=%d latencies=%v errors=%v delay=%v: Hedge = %q, %d, %v (fetches still running: %d)", n, lat, errs, delay, v, i, err, r.running.Load()))
			}
		})
	}
	wg.Wait()
	if n := bad.Load(); n > 0 {
		t.Errorf("%d of 200 concurrent random Hedge calls were wrong; one: %v", n, msg.Load())
	}
	noLeaks(t, base, "200 concurrent Hedge calls")
}

// ------------------------------------------------------------------ Limiter ----

// grants calls Wait from `callers` goroutines, `each` times, and returns every grant time
// since t0, sorted.
func grants(t *testing.T, l *collector.Limiter, t0 time.Time, callers, each int) []time.Duration {
	t.Helper()
	var mu sync.Mutex
	var got []time.Duration
	var wg sync.WaitGroup
	for range callers {
		wg.Go(func() {
			for range each {
				if err := l.Wait(context.Background()); err != nil {
					t.Errorf("Wait = %v with a context that is never cancelled", err)
					return
				}
				mu.Lock()
				got = append(got, time.Since(t0))
				mu.Unlock()
			}
		})
	}
	wg.Wait()
	slices.Sort(got)
	return got
}

// windowOK checks that no window of length tier.Per held more than tier.Limit grants,
// allowing tol for the time between a grant and the moment the test sees it.
func windowOK(t *testing.T, got []time.Duration, tier collector.Tier, tol time.Duration) {
	t.Helper()
	for i := 0; i+tier.Limit < len(got); i++ {
		if d := got[i+tier.Limit] - got[i]; d < tier.Per-tol {
			t.Errorf("tier %d per %v broken: %d grants within %v (from %v to %v after the start). The limit is a sliding window: any %v span, not clock buckets", tier.Limit, tier.Per, tier.Limit+1, ms(d), ms(got[i]), ms(got[i+tier.Limit]), tier.Per)
			return
		}
	}
}

func TestVerifyLimiterAllow(t *testing.T) {
	base := runtime.NumGoroutine()
	l := collector.NewLimiter(collector.Tier{Limit: 3, Per: 200 * time.Millisecond})
	var got []bool
	for range 5 {
		got = append(got, l.Allow())
	}
	if !slices.Equal(got, []bool{true, true, true, false, false}) {
		t.Errorf("Allow x5 with 3 per 200ms = %v; want [true true true false false]", got)
	}
	time.Sleep(220 * time.Millisecond)
	if !l.Allow() {
		t.Errorf("Allow 220ms later = false; the window has moved on, want true")
	}
	if runtime.NumGoroutine() > base {
		t.Errorf("NewLimiter or Allow started goroutines (%d before, %d after); a Limiter must start none", base, runtime.NumGoroutine())
	}
	free := collector.NewLimiter()
	for range 1000 {
		if !free.Allow() {
			t.Fatalf("a Limiter with no tiers refused a request")
		}
	}
}

func TestVerifyLimiterSlidingWindow(t *testing.T) {
	base := runtime.NumGoroutine()
	tier := collector.Tier{Limit: 10, Per: 300 * time.Millisecond}
	l := collector.NewLimiter(tier)
	t0 := time.Now()
	if !l.Allow() {
		t.Fatal("the first Allow on a new Limiter = false")
	}
	time.Sleep(200 * time.Millisecond)
	got := append([]time.Duration{0}, grants(t, l, t0, 20, 1)...)
	// One grant at 0, then 20 waiters from 200ms: 9 at 200ms, 1 at 300ms, 9 at 500ms, 1 at 600ms.
	windowOK(t, got, tier, 30*time.Millisecond)
	if last := got[len(got)-1]; last > 600*time.Millisecond+2*slack {
		t.Errorf("the last of 20 waiters was granted at %v; a sliding window allows it at 600ms (want under %v)", ms(last), 600*time.Millisecond+2*slack)
	}
	if early := got[9]; early > 200*time.Millisecond+slack {
		t.Errorf("the 9 slots free at 200ms were not all granted until %v; Wait waited longer than it had to", ms(early))
	}
	noLeaks(t, base, "Limiter, sliding window")
}

func TestVerifyLimiterTwoTiers(t *testing.T) {
	base := runtime.NumGoroutine()
	perMinute := collector.Tier{Limit: 10, Per: 1500 * time.Millisecond} // scaled down: "per minute"
	perSecond := collector.Tier{Limit: 4, Per: 200 * time.Millisecond}   // scaled down: "per second"
	l := collector.NewLimiter(perMinute, perSecond)
	t0 := time.Now()
	got := grants(t, l, t0, 11, 1)
	// 4 at 0, 4 at 200ms, 2 at 400ms (the long tier is full), then 1 at 1500ms.
	windowOK(t, got, perSecond, 30*time.Millisecond)
	windowOK(t, got, perMinute, 30*time.Millisecond)
	if len(got) != 11 {
		t.Fatalf("%d grants; want 11", len(got))
	}
	if g := got[9]; g > 400*time.Millisecond+2*slack {
		t.Errorf("the 10th grant came at %v; both tiers allowed it at 400ms", ms(g))
	}
	if g := got[10]; g < 1500*time.Millisecond-30*time.Millisecond || g > 1500*time.Millisecond+2*slack {
		t.Errorf("the 11th grant came at %v; the long tier (10 per 1.5s) allows it at 1.5s, no earlier and not much later", ms(g))
	}
	noLeaks(t, base, "Limiter, two tiers")
}

func TestVerifyLimiterCancelTakesNothing(t *testing.T) {
	base := runtime.NumGoroutine()
	l := collector.NewLimiter(collector.Tier{Limit: 1, Per: 400 * time.Millisecond}, collector.Tier{Limit: 100, Per: time.Hour})
	t0 := time.Now()
	if err := l.Wait(context.Background()); err != nil {
		t.Fatalf("first Wait = %v", err)
	}
	budget := errors.New("scrape budget used up")
	ctx, cancel := context.WithTimeoutCause(context.Background(), 100*time.Millisecond, budget)
	defer cancel()
	start := time.Now()
	err := l.Wait(ctx)
	if !errors.Is(err, budget) {
		t.Errorf("Wait with a 100ms timeout and a full limiter = %v; want context.Cause(ctx) (%v)", err, budget)
	}
	if el := time.Since(start); el > 100*time.Millisecond+slack {
		t.Errorf("Wait returned %v after its context's 100ms deadline", ms(el-100*time.Millisecond))
	}
	time.Sleep(time.Until(t0.Add(420 * time.Millisecond)))
	if !l.Allow() {
		t.Errorf("Allow at 420ms with 1 per 400ms = false; the Wait that gave up must not have taken (or reserved) a slot")
	}
	noLeaks(t, base, "Limiter, cancelled Wait")
}

func TestVerifyLimiterStress(t *testing.T) {
	base := runtime.NumGoroutine()
	fast := collector.Tier{Limit: 20, Per: 100 * time.Millisecond}
	slow := collector.Tier{Limit: 60, Per: 500 * time.Millisecond}
	l := collector.NewLimiter(fast, slow)
	t0 := time.Now()
	got := grants(t, l, t0, 8, 25) // 200 grants: about 1.5s
	windowOK(t, got, fast, 30*time.Millisecond)
	windowOK(t, got, slow, 30*time.Millisecond)
	if last := got[len(got)-1]; last > 1500*time.Millisecond+4*slack {
		t.Errorf("200 grants at 20 per 100ms and 60 per 500ms took %v; the limits allow them by 1.5s", ms(last))
	}
	noLeaks(t, base, "Limiter under load")
}
GO

info "go test -race -count=3 (your tests, the starter's tests, and the hidden tests, three times)"
if ! go test -race -count=3 -timeout 300s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A12 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the package crashed under test (see above)."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE|\s+goroutine |\s+example\.com/collector\.)' "$T/.out" | awk '!seen[$0]++' | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "Supervise heals hung, crashed and panicking wards, Hedge keeps the fastest answer and cancels the rest, the Limiter holds every tier, and nothing leaks (3 runs under -race)."
