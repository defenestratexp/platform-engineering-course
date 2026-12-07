#!/usr/bin/env bash
# Grades the alerting module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original test files from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package
#      (alerting_test), so they can only use the exported API
#   4. go test must pass with the race detector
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
cp "$DRILL_DIR/starter/alerting_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package alerting_test

import (
	"errors"
	"fmt"
	"sync"
	"testing"

	"example.com/alerting"
)

// Compile-time checks: these must satisfy Sender.
var (
	_ alerting.Sender = alerting.SenderFunc(nil)
	_ alerting.Sender = (*alerting.WebhookSender)(nil)
)

type zzFake struct {
	mu   sync.Mutex
	got  []alerting.Alert
	fail map[string]error
}

func (f *zzFake) Send(a alerting.Alert) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := f.fail[a.Host]; err != nil {
		return err
	}
	f.got = append(f.got, a)
	return nil
}

func TestVerifyValidate(t *testing.T) {
	for _, a := range []alerting.Alert{
		{Host: "web-1", Check: "disk", Severity: 1},
		{Host: "db-1", Check: "replication", Severity: 3},
	} {
		if err := alerting.Validate(a); err != nil {
			t.Errorf("Validate(%+v) = %v (%T), want a nil error", a, err, err)
		}
	}
	for _, tt := range []struct {
		a     alerting.Alert
		field string
	}{
		{alerting.Alert{Check: "disk", Severity: 1}, "Host"},
		{alerting.Alert{Host: "web-1", Severity: 1}, "Check"},
		{alerting.Alert{Host: "web-1", Check: "disk"}, "Severity"},
		{alerting.Alert{Host: "web-1", Check: "disk", Severity: 4}, "Severity"},
		{alerting.Alert{}, "Host"},
	} {
		err := alerting.Validate(tt.a)
		var ve *alerting.ValidationError
		if !errors.As(err, &ve) || ve == nil {
			t.Errorf("Validate(%+v) = %v, want a *ValidationError", tt.a, err)
			continue
		}
		if ve.Field != tt.field {
			t.Errorf("Validate(%+v) blamed %q, want %q", tt.a, ve.Field, tt.field)
		}
	}
}

func TestVerifySenderFunc(t *testing.T) {
	var got alerting.Alert
	var s alerting.Sender = alerting.SenderFunc(func(a alerting.Alert) error {
		got = a
		return errors.New("from func")
	})
	err := s.Send(alerting.Alert{Host: "h"})
	if got.Host != "h" || err == nil || err.Error() != "from func" {
		t.Errorf("SenderFunc.Send did not call the function: got %+v, err %v", got, err)
	}
}

func TestVerifyCounter(t *testing.T) {
	var c alerting.Counter
	if got := c.Get("x"); got != 0 {
		t.Errorf("zero Counter Get = %d, want 0", got)
	}
	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 50; j++ {
				c.Inc(fmt.Sprintf("host-%d", j%2))
			}
		}()
	}
	wg.Wait()
	if a, b := c.Get("host-0"), c.Get("host-1"); a != 500 || b != 500 {
		t.Errorf("after 1000 concurrent Incs: host-0 = %d, host-1 = %d, want 500 each", a, b)
	}
	var nilc *alerting.Counter
	if got := nilc.Get("x"); got != 0 {
		t.Errorf("nil *Counter Get = %d, want 0", got)
	}
	type incer interface{ Inc(string) }
	var i incer = &c
	i.Inc("via-interface")
	if c.Get("via-interface") != 1 {
		t.Errorf("Inc through an interface was lost")
	}
}

func TestVerifyDispatcher(t *testing.T) {
	down := errors.New("connection refused")
	fake := &zzFake{fail: map[string]error{"db-9": down}}
	d := alerting.NewDispatcher(fake)

	if err := d.Dispatch(alerting.Alert{Host: "web-1", Check: "disk", Severity: 2}); err != nil {
		t.Errorf("Dispatch(valid) = %v, want nil", err)
	}
	err := d.Dispatch(alerting.Alert{Host: "web-1", Check: "", Severity: 2})
	var ve *alerting.ValidationError
	if !errors.As(err, &ve) || ve.Field != "Check" {
		t.Errorf("Dispatch(invalid) = %v, want the *ValidationError for Check", err)
	}
	err = d.Dispatch(alerting.Alert{Host: "db-9", Check: "lag", Severity: 3})
	if !errors.Is(err, down) {
		t.Errorf("Dispatch(send fails) = %v, want an error wrapping the sender's", err)
	}
	if len(fake.got) != 1 || fake.got[0].Host != "web-1" {
		t.Errorf("sender received %+v, want only the valid web-1 alert", fake.got)
	}
	for host, want := range map[string][2]int{"web-1": {1, 1}, "db-9": {0, 1}, "other": {0, 0}} {
		if s, f := d.Sent(host), d.Failed(host); s != want[0] || f != want[1] {
			t.Errorf("%s: sent %d failed %d, want sent %d failed %d", host, s, f, want[0], want[1])
		}
	}

	calls := 0
	var mu sync.Mutex
	d2 := alerting.NewDispatcher(alerting.SenderFunc(func(a alerting.Alert) error {
		mu.Lock()
		calls++
		mu.Unlock()
		return nil
	}))
	var wg sync.WaitGroup
	for i := 0; i < 25; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 20; j++ {
				d2.Dispatch(alerting.Alert{Host: "edge", Check: "tls", Severity: 1})
				d2.Dispatch(alerting.Alert{Host: "edge", Check: "tls", Severity: 9})
			}
		}()
	}
	wg.Wait()
	if calls != 500 || d2.Sent("edge") != 500 || d2.Failed("edge") != 500 {
		t.Errorf("concurrent dispatch: sender called %d times, sent %d, failed %d; want 500 each", calls, d2.Sent("edge"), d2.Failed("edge"))
	}
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    unrunnable "this challenge needs the race detector, which needs cgo (CGO_ENABLED=1) and a C compiler such as gcc."
fi

info "go test $race (your tests, the starter's tests, and the verify cases)"
if ! go test $race -count=1 -timeout 120s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 30 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "alerting builds, is formatted and vetted, and passes every test under the race detector."
