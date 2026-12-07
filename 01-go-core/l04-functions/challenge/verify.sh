#!/usr/bin/env bash
# Grades the sweep module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original test files from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package
#      (sweep_test), so they can only use the exported API
#   4. go test must pass (with the race detector when cgo is available)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$W/." "$T/"
cp "$DRILL_DIR/starter/sweep_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package sweep_test

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"example.com/sweep"
)

func zzOpenFDs(t *testing.T) uint64 {
	t.Helper()
	ents, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		t.Skipf("cannot count open files: %v", err)
	}
	return uint64(len(ents))
}

func TestVerifyCountLines(t *testing.T) {
	dir := t.TempDir()
	var paths []string
	want := 0
	for i := 0; i < 300; i++ {
		n := i % 7
		body := strings.Repeat("GET /healthz 200\n", n)
		if i%5 == 0 {
			body += "no trailing newline"
			n++
		}
		want += n
		p := filepath.Join(dir, fmt.Sprintf("app-%03d.log", i))
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		paths = append(paths, p)
	}

	var old syscall.Rlimit
	if err := syscall.Getrlimit(syscall.RLIMIT_NOFILE, &old); err != nil {
		t.Skipf("getrlimit: %v", err)
	}
	limit := old
	limit.Cur = zzOpenFDs(t) + 24
	if err := syscall.Setrlimit(syscall.RLIMIT_NOFILE, &limit); err != nil {
		t.Skipf("setrlimit: %v", err)
	}
	got, err := sweep.CountLines(paths)
	if err := syscall.Setrlimit(syscall.RLIMIT_NOFILE, &old); err != nil {
		t.Fatalf("restoring the open-file limit: %v", err)
	}
	if err != nil {
		t.Fatalf("CountLines(300 files) with an open-file limit of %d: %v", limit.Cur, err)
	}
	if got != want {
		t.Errorf("CountLines(300 files) = %d, want %d", got, want)
	}

	if n, err := sweep.CountLines(nil); n != 0 || err != nil {
		t.Errorf("CountLines(nil) = (%d, %v), want (0, nil)", n, err)
	}
	missing := filepath.Join(dir, "gone.log")
	n, err := sweep.CountLines([]string{paths[1], missing, paths[2]})
	if err == nil || n != 0 || !strings.Contains(err.Error(), missing) {
		t.Errorf("CountLines with a missing file = (%d, %v), want 0 and an error naming %s", n, err, missing)
	}
}

func TestVerifyPrefixed(t *testing.T) {
	var got []string
	base := func(format string, args ...any) { got = append(got, fmt.Sprintf(format, args...)) }
	logf := sweep.Prefixed("[db-1] ", base)
	logf("vacuum done")
	logf("%s: %d rows, %.1f%%", "events", 1200, 12.5)
	logf("%v", []string{"a", "b"})
	want := []string{"[db-1] vacuum done", "[db-1] events: 1200 rows, 12.5%", "[db-1] [a b]"}
	if !slices.Equal(got, want) {
		t.Errorf("Prefixed logged %q, want %q", got, want)
	}
}

func TestVerifyTimed(t *testing.T) {
	var msgs []string
	fnDone := false
	loggedEarly := false
	logf := func(format string, args ...any) {
		if !fnDone {
			loggedEarly = true
		}
		msgs = append(msgs, fmt.Sprintf(format, args...))
	}
	boom := errors.New("rotate failed")
	err := sweep.Timed("rotate", logf, func() error {
		time.Sleep(40 * time.Millisecond)
		fnDone = true
		return boom
	})
	if err != boom {
		t.Errorf("Timed returned %v, want fn's error", err)
	}
	if len(msgs) != 1 {
		t.Fatalf("Timed called logf %d times, want 1: %q", len(msgs), msgs)
	}
	if loggedEarly {
		t.Errorf("Timed called logf before fn returned")
	}
	rest, ok := strings.CutPrefix(msgs[0], "rotate took ")
	d, perr := time.ParseDuration(rest)
	if !ok || perr != nil {
		t.Fatalf("Timed logged %q, want \"rotate took <duration>\"", msgs[0])
	}
	if d < 40*time.Millisecond {
		t.Errorf("Timed logged %v, but fn ran for at least 40ms", d)
	}
}

func TestVerifyApply(t *testing.T) {
	var log []string
	step := func(name string, fail bool, undo bool) sweep.Step {
		s := sweep.Step{Name: name, Do: func() error {
			log = append(log, "do "+name)
			if fail {
				return fmt.Errorf("%s exploded", name)
			}
			return nil
		}}
		if undo {
			s.Undo = func() { log = append(log, "undo "+name) }
		}
		return s
	}

	log = nil
	if err := sweep.Apply([]sweep.Step{step("a", false, true), step("b", false, true)}); err != nil {
		t.Errorf("Apply(all succeed) = %v, want nil", err)
	}
	if want := []string{"do a", "do b"}; !slices.Equal(log, want) {
		t.Errorf("Apply(all succeed) ran %q, want %q", log, want)
	}

	log = nil
	err := sweep.Apply([]sweep.Step{
		step("drain", false, true),
		step("snapshot", false, false),
		step("resize", false, true),
		step("upgrade", true, true),
		step("undrain", false, true),
	})
	want := []string{"do drain", "do snapshot", "do resize", "do upgrade", "undo resize", "undo drain"}
	if !slices.Equal(log, want) {
		t.Errorf("Apply(fail at upgrade) ran %q, want %q", log, want)
	}
	if err == nil || !strings.Contains(err.Error(), "upgrade") || !strings.Contains(err.Error(), "upgrade exploded") {
		t.Errorf("Apply(fail at upgrade) error = %v, want it to name the step and include its error", err)
	}

	log = nil
	err = sweep.Apply([]sweep.Step{step("first", true, true), step("second", false, true)})
	if err == nil || !slices.Equal(log, []string{"do first"}) {
		t.Errorf("Apply(fail at first) = %v, ran %q; want an error and only \"do first\"", err, log)
	}

	sentinel := errors.New("quota exceeded")
	err = sweep.Apply([]sweep.Step{{Name: "x", Do: func() error { return sentinel }}})
	if !errors.Is(err, sentinel) {
		t.Errorf("Apply's error %v does not wrap the step's error", err)
	}
	if err := sweep.Apply(nil); err != nil {
		t.Errorf("Apply(nil) = %v, want nil", err)
	}
}

func TestVerifyBackoff(t *testing.T) {
	next := sweep.NewBackoff(100*time.Millisecond, 3*time.Second)
	want := []time.Duration{100, 200, 400, 800, 1600, 3000, 3000, 3000}
	for i, w := range want {
		if got := next(); got != w*time.Millisecond {
			t.Errorf("delay %d = %v, want %v", i+1, got, w*time.Millisecond)
		}
	}
	for i := 0; i < 200; i++ {
		if got := next(); got != 3*time.Second {
			t.Fatalf("after %d more calls the delay is %v, want 3s (the max)", i+1, got)
		}
	}

	a := sweep.NewBackoff(time.Second, time.Hour)
	b := sweep.NewBackoff(time.Second, time.Hour)
	a()
	a()
	a()
	if got := b(); got != time.Second {
		t.Errorf("first delay of b after three calls of a = %v, want 1s", got)
	}
	if got := a(); got != 8*time.Second {
		t.Errorf("fourth delay of a = %v, want 8s", got)
	}

	big := sweep.NewBackoff(time.Duration(1)<<40, time.Duration(1)<<62)
	for i := 0; i < 100; i++ {
		if got := big(); got <= 0 || got > time.Duration(1)<<62 {
			t.Fatalf("call %d of a large backoff returned %v", i+1, got)
		}
	}
}

func TestVerifyNewPolicy(t *testing.T) {
	for _, tt := range []struct {
		in   sweep.Options
		want sweep.Policy
	}{
		{sweep.Options{}, sweep.Policy{Attempts: 3, Base: 100 * time.Millisecond, Max: 5 * time.Second}},
		{sweep.Options{Attempts: 7}, sweep.Policy{Attempts: 7, Base: 100 * time.Millisecond, Max: 5 * time.Second}},
		{sweep.Options{Base: time.Second, Max: time.Minute}, sweep.Policy{Attempts: 3, Base: time.Second, Max: time.Minute}},
		{sweep.Options{Attempts: 1, Base: time.Millisecond, Max: time.Millisecond}, sweep.Policy{Attempts: 1, Base: time.Millisecond, Max: time.Millisecond}},
	} {
		if got := sweep.NewPolicy(tt.in); got != tt.want {
			t.Errorf("NewPolicy(%+v) = %+v, want %+v", tt.in, got, tt.want)
		}
	}
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi

info "go test $race (your tests, the starter's tests, and the verify cases)"
if ! go test $race -count=1 -timeout 120s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 30 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "sweep builds, is formatted and vetted, and passes every test."
