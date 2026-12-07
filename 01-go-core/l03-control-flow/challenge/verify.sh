#!/usr/bin/env bash
# Grades the rollout module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original test files from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package
#      (rollout_test), so they can only use the exported API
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
cp "$DRILL_DIR/starter/rollout_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package rollout_test

import (
	"errors"
	"maps"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"example.com/rollout"
)

func zzWrite(t *testing.T, dir, name, body string) string {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestVerifyLoadConfigMerge(t *testing.T) {
	dir := t.TempDir()
	a := zzWrite(t, dir, "a.conf", "# defaults\n  region =  us-east-1 \nreplicas=2\n\n   # indented comment\nmode = a=b\n")
	b := zzWrite(t, dir, "b.conf", "replicas = 6\nalerting = on\n")
	got, err := rollout.LoadConfig(a, b)
	if err != nil {
		t.Fatalf("LoadConfig(a, b) error: %v", err)
	}
	want := map[string]string{"region": "us-east-1", "replicas": "6", "alerting": "on", "mode": "a=b"}
	if !maps.Equal(got, want) {
		t.Errorf("LoadConfig(a, b) = %v, want %v", got, want)
	}
	got, err = rollout.LoadConfig()
	if err != nil || got == nil || len(got) != 0 {
		t.Errorf("LoadConfig() = (%v, %v), want an empty map and nil", got, err)
	}
}

func TestVerifyLoadConfigErrors(t *testing.T) {
	dir := t.TempDir()
	good := zzWrite(t, dir, "good.conf", "region = us-east-1\n")
	bad := zzWrite(t, dir, "bad.conf", "region = eu-west-1\njust words\n")
	emptyKey := zzWrite(t, dir, "emptykey.conf", " = value\n")
	missing := filepath.Join(dir, "missing.conf")
	for _, paths := range [][]string{
		{missing},
		{missing, good},
		{good, missing},
		{good, missing, good},
		{bad},
		{good, bad},
		{bad, good},
		{emptyKey},
	} {
		cfg, err := rollout.LoadConfig(paths...)
		if err == nil {
			t.Errorf("LoadConfig(%v) returned no error (cfg = %v)", paths, cfg)
			continue
		}
		if cfg != nil {
			t.Errorf("LoadConfig(%v) returned an error and a non-nil map %v", paths, cfg)
		}
		named := false
		for _, p := range paths {
			if (p == missing || p == bad || p == emptyKey) && strings.Contains(err.Error(), p) {
				named = true
			}
		}
		if !named {
			t.Errorf("LoadConfig(%v) error %q does not name the failing file", paths, err)
		}
	}
	if _, err := rollout.LoadConfig(missing); err != nil && !errors.Is(err, os.ErrNotExist) {
		t.Logf("note: missing-file error does not wrap os.ErrNotExist: %v", err)
	}
}

func TestVerifyCategory(t *testing.T) {
	for code, want := range map[int]string{
		200: "ok", 204: "ok", 299: "ok",
		301: "redirect", 399: "redirect",
		400: "client", 404: "client", 428: "client", 429: "retry", 430: "client", 499: "client",
		500: "server", 501: "server", 502: "retry", 503: "retry", 504: "retry", 505: "server", 599: "server",
		0: "unknown", 199: "unknown", 600: "unknown", -1: "unknown",
	} {
		if got := rollout.Category(code); got != want {
			t.Errorf("Category(%d) = %q, want %q", code, got, want)
		}
	}
}

type zzStep struct {
	code int
	err  error
}

func zzProbe(steps []zzStep, calls *int) func() (int, error) {
	return func() (int, error) {
		s := steps[min(*calls, len(steps)-1)]
		*calls++
		return s.code, s.err
	}
}

func TestVerifyWaitReady(t *testing.T) {
	boom := errors.New("connection refused")
	for _, tt := range []struct {
		name      string
		steps     []zzStep
		max       int
		wantCalls int
		wantErr   bool
	}{
		{"ready first time", []zzStep{{200, nil}}, 5, 1, false},
		{"ready on third", []zzStep{{503, nil}, {502, nil}, {204, nil}}, 5, 3, false},
		{"errors then ready", []zzStep{{0, boom}, {0, boom}, {200, nil}}, 5, 3, false},
		{"429 is retried", []zzStep{{429, nil}, {200, nil}}, 5, 2, false},
		{"500 is retried", []zzStep{{500, nil}, {200, nil}}, 5, 2, false},
		{"404 stops at once", []zzStep{{503, nil}, {404, nil}, {200, nil}}, 5, 2, true},
		{"never ready", []zzStep{{503, nil}}, 4, 4, true},
		{"never answers", []zzStep{{0, boom}}, 3, 3, true},
		{"ready on the last attempt", []zzStep{{503, nil}, {503, nil}, {200, nil}}, 3, 3, false},
		{"one attempt", []zzStep{{503, nil}, {200, nil}}, 1, 1, true},
		{"zero attempts", []zzStep{{200, nil}}, 0, 0, true},
		{"negative attempts", []zzStep{{200, nil}}, -1, 0, true},
	} {
		calls := 0
		n, err := rollout.WaitReady(zzProbe(tt.steps, &calls), tt.max)
		if calls != tt.wantCalls || n != tt.wantCalls {
			t.Errorf("%s: probe called %d times, WaitReady returned %d; want %d", tt.name, calls, n, tt.wantCalls)
		}
		if (err != nil) != tt.wantErr {
			t.Errorf("%s: error = %v, want error: %v", tt.name, err, tt.wantErr)
		}
	}
}

func TestVerifySummary(t *testing.T) {
	counts := map[string]int{
		"web-2": 12, "db-1": 3, "web-1": 0, "cache-1": 7, "queue-3": 1,
		"queue-1": 4, "edge-9": 2, "batch-4": 5, "api-1": 8, "api-10": 9,
	}
	want := "api-1=8 api-10=9 batch-4=5 cache-1=7 db-1=3 edge-9=2 queue-1=4 queue-3=1 web-1=0 web-2=12"
	for i := 0; i < 50; i++ {
		if got := rollout.Summary(counts); got != want {
			t.Fatalf("Summary run %d = %q, want %q", i+1, got, want)
		}
	}
	if got := rollout.Summary(nil); got != "" {
		t.Errorf("Summary(nil) = %q, want \"\"", got)
	}
	if got := rollout.Summary(map[string]int{"only": 1}); got != "only=1" {
		t.Errorf("Summary(one) = %q, want %q", got, "only=1")
	}
}

func TestVerifyPlanChecks(t *testing.T) {
	hosts := []string{"web-1", "web-2", "db-1", "cache-1"}
	checks := rollout.PlanChecks(hosts)
	if len(checks) != len(hosts) {
		t.Fatalf("PlanChecks returned %d checks for %d hosts", len(checks), len(hosts))
	}
	for i, c := range checks {
		if c.Host != hosts[i] {
			t.Errorf("checks[%d].Host = %q, want %q", i, c.Host, hosts[i])
		}
		if got, want := c.Run(), "ping "+hosts[i]; got != want {
			t.Errorf("checks[%d].Run() = %q, want %q", i, got, want)
		}
	}
	if got := rollout.PlanChecks(nil); len(got) != 0 {
		t.Errorf("PlanChecks(nil) = %v, want no checks", got)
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

pass "rollout builds, is formatted and vetted, and passes every test."
