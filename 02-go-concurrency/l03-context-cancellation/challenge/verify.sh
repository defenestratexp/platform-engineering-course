#!/usr/bin/env bash
# Grades the jobrun module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the starter's jobrun_test.go is put back (put your own tests in other files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. hidden tests, written below as an external test package (jobrun_test), run jobs that
#      succeed, fail in a stage, hit a deadline, and get cancelled at random moments. They
#      time how long Run takes to stop, check the error and its cause, count Do calls made
#      after the stop, check every Close ran once and at the right time, and compare
#      runtime.NumGoroutine() before and after
#   4. go test -race must pass (the race detector is required for this module)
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
cp "$DRILL_DIR/starter/jobrun_test.go" "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n "${2:-25}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/src/zz_verify_test.go" <<'GO'
package jobrun_test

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

	"example.com/jobrun"
)

type ctxKey struct{}

// stopBudget is how long Run may take to return after a failure or a cancellation.
const stopBudget = 100 * time.Millisecond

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
	deadline := time.Now().Add(500 * time.Millisecond)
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
			if strings.Contains(g, "example.com/jobrun.") {
				keep = append(keep, g)
			}
		}
		if len(keep) > 4 {
			keep = keep[:4]
		}
		t.Errorf("%s: %d goroutine(s) Run started were still running after it returned. Some of them:\n%s", what, n-base, strings.Join(keep, "\n\n"))
	}
}

// tracker instruments the stages of one run.
type tracker struct {
	stopped   atomic.Bool // set by the test when it cancels or a stage fails
	lateCalls atomic.Int64
	missing   atomic.Int64 // Do calls whose context lacked the caller's value
	mu        sync.Mutex
	inflight  map[string]int
	closes    map[string]int
	badClose  []string
}

func newTracker() *tracker {
	return &tracker{inflight: map[string]int{}, closes: map[string]int{}}
}

// stage builds a cooperative stage: each Do waits d (or until ctx is done), then appends
// "|name" to the item. fail, if set, decides which items fail.
func (tr *tracker) stage(name string, workers int, d func() time.Duration, fail func(string) error) jobrun.Stage {
	return jobrun.Stage{
		Name:    name,
		Workers: workers,
		Do: func(ctx context.Context, item string) (string, error) {
			if tr.stopped.Load() && ctx.Err() != nil {
				tr.lateCalls.Add(1)
			}
			if ctx.Value(ctxKey{}) != "trace-7" {
				tr.missing.Add(1)
			}
			tr.mu.Lock()
			tr.inflight[name]++
			tr.mu.Unlock()
			defer func() {
				tr.mu.Lock()
				tr.inflight[name]--
				tr.mu.Unlock()
			}()
			if fail != nil {
				if err := fail(item); err != nil {
					return "", err
				}
			}
			if wait := d(); wait > 0 {
				t := time.NewTimer(wait)
				defer t.Stop()
				select {
				case <-t.C:
				case <-ctx.Done():
					return "", context.Cause(ctx)
				}
			}
			return item + "|" + name, nil
		},
		Close: func() {
			tr.mu.Lock()
			defer tr.mu.Unlock()
			tr.closes[name]++
			if tr.inflight[name] != 0 {
				tr.badClose = append(tr.badClose, name)
			}
		},
	}
}

func (tr *tracker) check(t *testing.T, stages []jobrun.Stage, workers int) {
	t.Helper()
	tr.mu.Lock()
	defer tr.mu.Unlock()
	for _, st := range stages {
		if n := tr.closes[st.Name]; n != 1 {
			t.Errorf("stage %s: Close was called %d times by the time Run returned; want exactly once, before Run returns", st.Name, n)
		}
	}
	if len(tr.badClose) > 0 {
		t.Errorf("Close was called while Do calls of the same stage were still running (%v); Close comes after the stage's last Do returns", tr.badClose)
	}
	if n := tr.lateCalls.Load(); n > int64(2*workers) {
		t.Errorf("%d Do calls started after the run was stopped; once it stops, no stage may start a new Do call", n)
	}
	if n := tr.missing.Load(); n > 0 {
		t.Errorf("%d Do calls got a context without the value the caller put in Run's context; derive Do's context from Run's ctx", n)
	}
}

func items(n int) []string {
	s := make([]string, n)
	for i := range s {
		s[i] = fmt.Sprintf("item-%d", i)
	}
	return s
}

func baseCtx() context.Context { return context.WithValue(context.Background(), ctxKey{}, "trace-7") }

func none() time.Duration { return 0 }

func TestVerifySuccess(t *testing.T) {
	base := runtime.NumGoroutine()
	tr := newTracker()
	jitter := func() time.Duration { return time.Duration(rand.IntN(300)) * time.Microsecond }
	stages := []jobrun.Stage{tr.stage("fetch", 4, jitter, nil), tr.stage("render", 1, none, nil), tr.stage("apply", 3, jitter, nil)}
	in := items(300)
	var got []string
	var err error
	within(t, 20*time.Second, "Run (300 items, 3 stages)", func() { got, err = jobrun.Run(baseCtx(), in, stages...) })
	if err != nil {
		t.Fatalf("Run = %v; want success", err)
	}
	for i := range in {
		if want := in[i] + "|fetch|render|apply"; i >= len(got) || got[i] != want {
			t.Fatalf("result %d: want %q (results in input order, through every stage in order); got %d results", i, want, len(got))
		}
	}
	tr.check(t, stages, 8)
	noLeaks(t, base, "a successful run")

	got, err = jobrun.Run(baseCtx(), nil, tr.stage("only", 2, none, nil))
	if err != nil || len(got) != 0 {
		t.Errorf("Run with no items = %q, %v; want no results, no error", got, err)
	}
	if got, err := jobrun.Run(baseCtx(), []string{"a"}); err != nil || !slices.Equal(got, []string{"a"}) {
		t.Errorf("Run with no stages = %q, %v; want the items back", got, err)
	}
}

func TestVerifyStageFails(t *testing.T) {
	base := runtime.NumGoroutine()
	tr := newTracker()
	boom := errors.New("render: template missing")
	var failedAt atomic.Int64
	var sawCause atomic.Value
	slow := func() time.Duration { return 2 * time.Millisecond }
	stages := []jobrun.Stage{
		tr.stage("fetch", 4, slow, nil),
		tr.stage("render", 2, slow, func(item string) error {
			if strings.HasPrefix(item, "item-37|") {
				tr.stopped.Store(true)
				failedAt.Store(time.Now().UnixNano())
				return boom
			}
			return nil
		}),
		tr.stage("apply", 2, slow, nil),
	}
	// One fetch call blocks until its context ends, and records why it ended.
	inner := stages[0].Do
	stages[0].Do = func(ctx context.Context, item string) (string, error) {
		if item == "item-0" {
			<-ctx.Done()
			sawCause.Store(fmt.Sprint(context.Cause(ctx)))
			return "", ctx.Err()
		}
		return inner(ctx, item)
	}
	var err error
	within(t, 10*time.Second, "Run with a failing stage", func() {
		_, err = jobrun.Run(baseCtx(), items(400), stages...)
	})
	returned := time.Now()
	var se *jobrun.StageError
	if !errors.As(err, &se) || !errors.Is(err, boom) {
		t.Fatalf("Run = %v; want a *StageError wrapping the stage's error", err)
	}
	if se.Stage != "render" || se.Item != "item-37" {
		t.Errorf("StageError = {Stage %q, Item %q}; want {render, item-37} (the original input item)", se.Stage, se.Item)
	}
	if d := returned.Sub(time.Unix(0, failedAt.Load())); d > stopBudget+50*time.Millisecond {
		t.Errorf("Run returned %v after the failing Do call; want under %v", d.Round(time.Millisecond), stopBudget)
	}
	if c, _ := sawCause.Load().(string); c != se.Error() {
		t.Errorf("an in-flight Do saw context.Cause(ctx) = %q; want the *StageError (%q)", c, se.Error())
	}
	tr.check(t, stages, 8)
	noLeaks(t, base, "a run with a failing stage")
}

func TestVerifyDeadline(t *testing.T) {
	base := runtime.NumGoroutine()
	tr := newTracker()
	stages := []jobrun.Stage{tr.stage("plan", 1, func() time.Duration { return 30 * time.Millisecond }, nil), tr.stage("apply", 2, none, nil)}
	ctx, cancel := context.WithTimeout(baseCtx(), 120*time.Millisecond)
	defer cancel()
	start := time.Now()
	var err error
	within(t, 10*time.Second, "Run with a deadline", func() { _, err = jobrun.Run(ctx, items(100), stages...) })
	tr.stopped.Store(true)
	el := time.Since(start)
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("Run with a 120ms deadline on a 3s job = %v; want context.DeadlineExceeded", err)
	}
	if el < 110*time.Millisecond || el > 120*time.Millisecond+stopBudget+30*time.Millisecond {
		t.Errorf("Run returned after %v with a 120ms deadline; want about 120ms (at most %v after it)", el.Round(time.Millisecond), stopBudget)
	}
	tr.check(t, stages, 3)
	noLeaks(t, base, "a run that hit its deadline")
}

func TestVerifyAlreadyCancelled(t *testing.T) {
	why := errors.New("change freeze")
	ctx, cancel := context.WithCancelCause(baseCtx())
	cancel(why)
	var calls atomic.Int64
	st := jobrun.Stage{Name: "x", Workers: 3, Do: func(ctx context.Context, s string) (string, error) {
		calls.Add(1)
		return s, nil
	}}
	var err error
	within(t, 5*time.Second, "Run with a cancelled context", func() { _, err = jobrun.Run(ctx, items(50), st) })
	if !errors.Is(err, why) {
		t.Errorf("Run with an already-cancelled context = %v; want its cause (%v)", err, why)
	}
	if n := calls.Load(); n != 0 {
		t.Errorf("Run made %d Do calls with an already-cancelled context; want none", n)
	}
}

func TestVerifyCancelAtRandomPoints(t *testing.T) {
	for round := range 30 {
		base := runtime.NumGoroutine()
		tr := newTracker()
		nStages := 1 + rand.IntN(3)
		var stages []jobrun.Stage
		workers := 0
		for s := range nStages {
			w := 1 + rand.IntN(5)
			workers += w
			stages = append(stages, tr.stage(fmt.Sprint("s", s), w, func() time.Duration {
				return time.Duration(rand.IntN(3000)) * time.Microsecond
			}, nil))
		}
		n := 50 + rand.IntN(450)
		why := fmt.Errorf("operator abort #%d", round)
		ctx, cancel := context.WithCancelCause(baseCtx())
		after := time.Duration(rand.IntN(40)) * time.Millisecond

		var got []string
		var err error
		var cancelledAt time.Time
		done := make(chan struct{})
		go func() {
			defer close(done)
			got, err = jobrun.Run(ctx, items(n), stages...)
		}()
		timer := time.NewTimer(after)
		select {
		case <-done:
		case <-timer.C:
			tr.stopped.Store(true)
			cancelledAt = time.Now()
			cancel(why)
			select {
			case <-done:
			case <-time.After(5 * time.Second):
				t.Fatalf("round %d: Run did not return within 5s of being cancelled", round)
			}
		}
		returned := time.Now()
		cancel(nil)
		desc := fmt.Sprintf("round %d (%d stages, %d workers, %d items, cancelled after %v)", round, nStages, workers, n, after)
		if cancelledAt.IsZero() || err == nil {
			// It finished first: it must have finished properly.
			if err != nil || len(got) != n {
				t.Fatalf("%s: Run = %d results, %v before any cancellation; want %d results", desc, len(got), err, n)
			}
		} else {
			if !errors.Is(err, why) {
				t.Fatalf("%s: Run = %v; want context.Cause(ctx), here %q", desc, err, why)
			}
			if d := returned.Sub(cancelledAt); d > stopBudget {
				t.Fatalf("%s: Run returned %v after the cancel; want under %v", desc, d.Round(time.Millisecond), stopBudget)
			}
		}
		tr.check(t, stages, workers)
		noLeaks(t, base, desc)
		if t.Failed() {
			return
		}
	}
}
GO

info "go test -race (your tests, the starter's tests, and the hidden tests)"
if ! go test -race -count=1 -timeout 180s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A12 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the package crashed under test (see above)."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE|\s+goroutine |\s+example\.com/jobrun\.)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "Run finishes jobs, stops within 100ms on failure, deadline or cancel, returns the cause, closes every stage once, and leaks nothing."
