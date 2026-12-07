#!/usr/bin/env bash
# Grades the logship module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the starter's logship_test.go is put back (put your own tests in other files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. hidden tests, written below as an external test package (logship_test), drive each
#      stage and the whole pipeline: big inputs, many workers, a slow trickle, a failing
#      sink, and early stops. After each one they check that no goroutine is left behind
#      by comparing runtime.NumGoroutine() with the count before the test.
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
cp "$DRILL_DIR/starter/logship_test.go" "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n "${2:-25}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/src/zz_verify_test.go" <<'GO'
package logship_test

import (
	"errors"
	"fmt"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"example.com/logship"
)

// within runs f and fails the test if it hasn't returned after d.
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
		t.Fatalf("%s did not return within %v: something is blocked forever (a deadlock). %s", what, d, stacks())
	}
}

// stacks returns the stacks of goroutines running logship code.
func stacks() string {
	buf := make([]byte, 1<<20)
	buf = buf[:runtime.Stack(buf, true)]
	var keep []string
	for _, g := range strings.Split(string(buf), "\n\n") {
		if strings.Contains(g, "example.com/logship.") && !strings.Contains(g, "zz_verify_test.go") {
			keep = append(keep, g)
		}
	}
	if len(keep) > 6 {
		keep = append(keep[:6], fmt.Sprintf("... and %d more", len(keep)-6))
	}
	return "Goroutines in logship code:\n" + strings.Join(keep, "\n\n")
}

// noLeaks waits up to 2s for the goroutine count to fall back to base.
func noLeaks(t *testing.T, base int, what string) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	n := runtime.NumGoroutine()
	for n > base && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
		n = runtime.NumGoroutine()
	}
	if n > base {
		t.Errorf("%s: %d goroutine(s) were still running 2s later (a goroutine leak). %s", what, n-base, stacks())
	}
}

func logLines(n int) ([]string, int) {
	var lines []string
	bad := 0
	for i := range n {
		if i%10 == 7 {
			lines = append(lines, fmt.Sprintf("garbage line %d", i))
			bad++
			continue
		}
		lvl := []string{"DEBUG", "INFO", "WARN", "ERROR"}[i%4]
		lines = append(lines, fmt.Sprintf("2026-03-01T10:%02d:%02dZ %s msg %d", (i/60)%60, i%60, lvl, i))
	}
	return lines, bad
}

func msgs(es []logship.Entry) []string {
	var m []string
	for _, e := range es {
		m = append(m, e.Msg)
	}
	slices.Sort(m)
	return m
}

func wantMsgs(lines []string) []string {
	var m []string
	for _, l := range lines {
		if e, ok := logship.ParseLine(l); ok {
			m = append(m, e.Msg)
		}
	}
	slices.Sort(m)
	return m
}

func TestVerifyLines(t *testing.T) {
	base := runtime.NumGoroutine()
	done := make(chan struct{})
	var got []string
	within(t, 5*time.Second, "reading every line from Lines", func() {
		for l := range logship.Lines(done, strings.NewReader("a\n\n  \nb c\r\nd")) {
			got = append(got, l)
		}
	})
	if !slices.Equal(got, []string{"a", "b c", "d"}) {
		t.Errorf("Lines sent %q, want [a \"b c\" d] (blank lines skipped, no line endings)", got)
	}
	close(done)
	noLeaks(t, base, "Lines, read to the end")
}

func TestVerifyLinesStopsWhenDone(t *testing.T) {
	base := runtime.NumGoroutine()
	lines, _ := logLines(5000)
	done := make(chan struct{})
	ch := logship.Lines(done, strings.NewReader(strings.Join(lines, "\n")))
	<-ch
	<-ch
	close(done) // the consumer gives up after two lines
	noLeaks(t, base, "Lines, after done was closed while lines were left to send")
}

func TestVerifyParseManyWorkers(t *testing.T) {
	base := runtime.NumGoroutine()
	lines, bad := logLines(20000)
	done := make(chan struct{})
	defer close(done)
	in := make(chan string)
	go func() {
		defer close(in)
		for _, l := range lines {
			in <- l
		}
	}()
	var malformed atomic.Int64
	var got []logship.Entry
	within(t, 10*time.Second, "Parse with 8 workers", func() {
		for e := range logship.Parse(done, in, 8, &malformed) {
			got = append(got, e)
		}
	})
	if !slices.Equal(msgs(got), wantMsgs(lines)) {
		t.Errorf("Parse with 8 workers produced %d entries, want %d, each well-formed line exactly once", len(got), len(lines)-bad)
	}
	if malformed.Load() != int64(bad) {
		t.Errorf("Parse counted %d malformed lines, want %d", malformed.Load(), bad)
	}
	noLeaks(t, base, "Parse, read to the end")
}

func TestVerifyParseStopsWhenDone(t *testing.T) {
	base := runtime.NumGoroutine()
	done := make(chan struct{})
	in := make(chan string)
	go func() {
		defer close(in)
		for i := 0; ; i++ {
			select {
			case in <- fmt.Sprintf("2026-03-01T10:00:00Z INFO line %d", i):
			case <-done:
				return
			}
		}
	}()
	out := logship.Parse(done, in, 4, nil)
	for range 3 {
		<-out
	}
	close(done)
	noLeaks(t, base, "Parse with 4 workers, after done was closed mid-stream")
}

func entries(n int) []logship.Entry {
	es := make([]logship.Entry, n)
	for i := range es {
		es[i] = logship.Entry{Time: "2026-03-01T10:00:00Z", Level: "INFO", Msg: fmt.Sprint(i)}
	}
	return es
}

func TestVerifyBatchSizes(t *testing.T) {
	base := runtime.NumGoroutine()
	done := make(chan struct{})
	defer close(done)
	in := make(chan logship.Entry)
	all := entries(1000)
	go func() {
		defer close(in)
		for _, e := range all {
			in <- e
		}
	}()
	var batches [][]logship.Entry
	within(t, 10*time.Second, "Batch over 1000 entries", func() {
		for b := range logship.Batch(done, in, 64, time.Minute) {
			batches = append(batches, b)
		}
	})
	var flat []logship.Entry
	for i, b := range batches {
		if len(b) == 0 || len(b) > 64 {
			t.Fatalf("batch %d has %d entries; want 1 to 64 (size 64)", i, len(b))
		}
		if i < len(batches)-1 && len(b) != 64 {
			t.Errorf("batch %d has %d entries; with a long maxWait every batch but the last should be full", i, len(b))
		}
		flat = append(flat, b...)
	}
	if !slices.Equal(flat, all) {
		t.Errorf("Batch lost, duplicated or reordered entries: got %d entries back, want all 1000 in order", len(flat))
	}
	noLeaks(t, base, "Batch, read to the end")
}

func TestVerifyBatchTrickle(t *testing.T) {
	base := runtime.NumGoroutine()
	done := make(chan struct{})
	defer close(done)
	in := make(chan logship.Entry)
	start := time.Now()
	go func() {
		defer close(in)
		for _, e := range entries(60) { // one entry every 15ms for about 900ms
			in <- e
			time.Sleep(15 * time.Millisecond)
		}
	}()
	var first time.Duration
	n, total := 0, 0
	within(t, 10*time.Second, "Batch over a slow trickle of entries", func() {
		for b := range logship.Batch(done, in, 1000, 150*time.Millisecond) {
			if n == 0 {
				first = time.Since(start)
			}
			n++
			total += len(b)
		}
	})
	if total != 60 {
		t.Errorf("Batch passed on %d of 60 entries", total)
	}
	if n < 3 || first > 500*time.Millisecond {
		t.Errorf("entries arrived every 15ms for ~900ms with maxWait 150ms: got %d batch(es), the first after %v. "+
			"A partial batch must be sent 150ms after its FIRST entry, however steadily more entries arrive.", n, first.Round(time.Millisecond))
	}

	in2 := make(chan logship.Entry)
	out2 := logship.Batch(done, in2, 10, 30*time.Millisecond)
	select {
	case b := <-out2:
		t.Errorf("Batch sent a batch of %d entries when no entry had arrived; an empty batch is never sent", len(b))
	case <-time.After(250 * time.Millisecond):
	}
	close(in2)
	within(t, 2*time.Second, "Batch closing its output after its input closed", func() {
		for b := range out2 {
			t.Errorf("Batch sent a batch of %d entries when no entry had arrived", len(b))
		}
	})
	noLeaks(t, base, "Batch")
}

func TestVerifyShipManyBatches(t *testing.T) {
	base := runtime.NumGoroutine()
	done := make(chan struct{})
	defer close(done)
	batches := make(chan []logship.Entry, 50)
	for range 50 {
		batches <- entries(10)
	}
	close(batches)
	var inflight, peak, calls atomic.Int64
	sink := func(b []logship.Entry) error {
		calls.Add(1)
		n := inflight.Add(1)
		for {
			p := peak.Load()
			if n <= p || peak.CompareAndSwap(p, n) {
				break
			}
		}
		time.Sleep(5 * time.Millisecond)
		inflight.Add(-1)
		return nil
	}
	var shipped int
	var err error
	within(t, 10*time.Second, "Ship with 50 batches and 3 workers", func() {
		shipped, err = logship.Ship(done, batches, 3, sink)
	})
	if err != nil || shipped != 500 || calls.Load() != 50 {
		t.Errorf("Ship = %d, %v after %d sink calls; want 500, nil after 50", shipped, err, calls.Load())
	}
	if p := peak.Load(); p > 3 || p < 2 {
		t.Errorf("Ship ran at most %d sink calls at once with 3 workers; want 2 or 3 at peak, never more than 3", p)
	}
	noLeaks(t, base, "Ship")
}

func TestVerifyShipStopsOnError(t *testing.T) {
	base := runtime.NumGoroutine()
	done := make(chan struct{})
	defer close(done)
	batches := make(chan []logship.Entry, 200)
	for range 200 {
		batches <- entries(5)
	}
	close(batches)
	boom := errors.New("collector returned 503")
	var calls, okEntries atomic.Int64
	sink := func(b []logship.Entry) error {
		time.Sleep(2 * time.Millisecond)
		if calls.Add(1) == 5 {
			return boom
		}
		okEntries.Add(int64(len(b)))
		return nil
	}
	var shipped int
	var err error
	within(t, 10*time.Second, "Ship with a failing sink", func() {
		shipped, err = logship.Ship(done, batches, 4, sink)
	})
	if !errors.Is(err, boom) {
		t.Errorf("Ship returned %v; want the sink's error", err)
	}
	if c := calls.Load(); c > 20 {
		t.Errorf("the 5th of 200 sink calls failed, but Ship made %d calls in all; after a failure it must start no new calls", c)
	}
	if int64(shipped) != okEntries.Load() {
		t.Errorf("Ship reported %d entries shipped, but the sink accepted %d", shipped, okEntries.Load())
	}
	noLeaks(t, base, "Ship after a sink error")
}

type collector struct {
	mu    sync.Mutex
	got   []logship.Entry
	calls int
	failN int
	err   error
}

func (c *collector) sink(b []logship.Entry) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.calls++
	if c.calls == c.failN {
		return c.err
	}
	c.got = append(c.got, b...)
	return nil
}

func TestVerifyRun(t *testing.T) {
	base := runtime.NumGoroutine()
	lines, bad := logLines(30000)
	c := &collector{}
	var st logship.Stats
	var err error
	within(t, 20*time.Second, "Run over 30000 lines", func() {
		st, err = logship.Run(strings.NewReader(strings.Join(lines, "\n")),
			logship.Config{Parsers: 4, Workers: 3, BatchSize: 100, MaxWait: 50 * time.Millisecond}, c.sink)
	})
	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	if !slices.Equal(msgs(c.got), wantMsgs(lines)) {
		t.Errorf("the sink received %d entries; want each of the %d well-formed lines exactly once", len(c.got), len(lines)-bad)
	}
	if st.Shipped != len(lines)-bad || st.Malformed != bad {
		t.Errorf("Stats = %+v; want Shipped %d, Malformed %d", st, len(lines)-bad, bad)
	}
	noLeaks(t, base, "Run")
}

func TestVerifyRunSinkFails(t *testing.T) {
	base := runtime.NumGoroutine()
	lines, _ := logLines(50000)
	boom := errors.New("collector unreachable")
	c := &collector{failN: 3, err: boom}
	var err error
	within(t, 10*time.Second, "Run with a sink that fails", func() {
		_, err = logship.Run(strings.NewReader(strings.Join(lines, "\n")),
			logship.Config{Parsers: 4, Workers: 2, BatchSize: 50, MaxWait: 50 * time.Millisecond}, c.sink)
	})
	if !errors.Is(err, boom) {
		t.Errorf("Run returned %v; want an error wrapping the sink's", err)
	}
	c.mu.Lock()
	calls := c.calls
	c.mu.Unlock()
	if calls > 20 {
		t.Errorf("the sink's 3rd call failed, but Run went on to make %d calls; it must stop shipping after a failure", calls)
	}
	noLeaks(t, base, "Run after the sink failed")
}
GO

info "go test -race (your tests, the starter's tests, and the hidden tests)"
if ! go test -race -count=1 -timeout 180s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A12 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the package crashed under test (see the panic above)."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE|\s+Goroutines in logship|\s+goroutine |\s+example\.com/logship\.)' "$T/.out" | head -n 50 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the pipeline delivers every entry, never deadlocks or panics, flushes on time, stops on failure and leaks no goroutines."
