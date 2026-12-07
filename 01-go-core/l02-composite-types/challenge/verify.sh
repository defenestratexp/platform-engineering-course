#!/usr/bin/env bash
# Grades the waves module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original test files from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package
#      (waves_test), so they can only use the exported API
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
cp "$DRILL_DIR/starter/waves_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package waves_test

import (
	"encoding/json"
	"fmt"
	"maps"
	"slices"
	"testing"

	"example.com/waves"
)

func zzNames(n int) []string {
	out := make([]string, 0, n+8) // spare capacity, so aliasing bugs show up
	for i := 1; i <= n; i++ {
		out = append(out, fmt.Sprintf("host-%02d", i))
	}
	return out
}

func TestVerifyChunkShape(t *testing.T) {
	for _, tt := range []struct {
		n, size int
		want    []int
	}{
		{0, 3, nil},
		{1, 3, []int{1}},
		{6, 3, []int{3, 3}},
		{7, 3, []int{3, 3, 1}},
		{5, 1, []int{1, 1, 1, 1, 1}},
		{4, 10, []int{4}},
		{4, 0, nil},
		{4, -2, nil},
	} {
		names := zzNames(tt.n)
		got := waves.Chunk(names, tt.size)
		var lens []int
		var flat []string
		for _, w := range got {
			lens = append(lens, len(w))
			flat = append(flat, w...)
		}
		if !slices.Equal(lens, tt.want) {
			t.Errorf("Chunk(%d names, %d) wave sizes = %v, want %v", tt.n, tt.size, lens, tt.want)
			continue
		}
		if len(tt.want) > 0 && !slices.Equal(flat, names) {
			t.Errorf("Chunk(%d names, %d) lost or reordered names: %q", tt.n, tt.size, flat)
		}
	}
}

func TestVerifyChunkIndependent(t *testing.T) {
	names := zzNames(7)
	got := waves.Chunk(names, 3)
	got[0] = append(got[0], "canary-a")
	got[1] = append(got[1], "canary-b")
	got[2] = append(got[2], "canary-c")
	want := [][]string{
		{"host-01", "host-02", "host-03", "canary-a"},
		{"host-04", "host-05", "host-06", "canary-b"},
		{"host-07", "canary-c"},
	}
	for i := range want {
		if !slices.Equal(got[i], want[i]) {
			t.Errorf("after appending to every wave, wave %d = %q, want %q", i, got[i], want[i])
		}
	}
	if !slices.Equal(names, zzNames(7)) {
		t.Errorf("appending to the waves changed the input: %q", names)
	}
	if extra := names[:cap(names)][7]; extra != "" {
		t.Errorf("appending to the last wave wrote %q into the input's spare capacity", extra)
	}

	names2 := zzNames(4)
	got2 := waves.Chunk(names2, 2)
	names2[0], names2[3] = "changed", "changed"
	if got2[0][0] != "host-01" || got2[1][1] != "host-04" {
		t.Errorf("changing the input after Chunk changed the waves: %q", got2)
	}
	got2[0][1] = "edited"
	if names2[1] != "host-02" {
		t.Errorf("editing a wave changed the input: %q", names2)
	}
}

func TestVerifyDedupe(t *testing.T) {
	for _, tt := range []struct {
		in, want []string
	}{
		{[]string{"a", "b", "a", "c", "b", "d"}, []string{"a", "b", "c", "d"}},
		{[]string{"x", "x", "x"}, []string{"x"}},
		{[]string{"z", "y", "x"}, []string{"z", "y", "x"}},
		{[]string{"", "a", ""}, []string{"", "a"}},
	} {
		in := slices.Clone(tt.in)
		got := waves.Dedupe(in)
		if !slices.Equal(got, tt.want) {
			t.Errorf("Dedupe(%q) = %q, want %q", tt.in, got, tt.want)
		}
		if !slices.Equal(in, tt.in) {
			t.Errorf("Dedupe(%q) modified its input to %q", tt.in, in)
		}
		got = append(got, "appended")
		if !slices.Equal(in, tt.in) {
			t.Errorf("appending to Dedupe's result modified the input to %q", in)
		}
	}
	for _, in := range [][]string{nil, {}} {
		got := waves.Dedupe(in)
		if got == nil {
			t.Errorf("Dedupe(%#v) = nil, want an empty non-nil slice", in)
		}
		b, _ := json.Marshal(map[string][]string{"hosts": got})
		if string(b) != `{"hosts":[]}` {
			t.Errorf("Dedupe(%#v) encodes as %s, want {\"hosts\":[]}", in, b)
		}
	}
}

func TestVerifyByRole(t *testing.T) {
	hosts := []waves.Host{
		{Name: "web-1", Role: "web"},
		{Name: "db-1", Role: "db"},
		{Name: "tmp-1"},
		{Name: "web-2", Role: "web"},
		{Name: "tmp-2", Role: ""},
	}
	got := waves.ByRole(hosts)
	want := map[string][]string{
		"web":        {"web-1", "web-2"},
		"db":         {"db-1"},
		"unassigned": {"tmp-1", "tmp-2"},
	}
	if !maps.EqualFunc(got, want, slices.Equal[[]string]) {
		t.Errorf("ByRole = %q, want %q", got, want)
	}
	for _, in := range [][]waves.Host{nil, {}} {
		got := waves.ByRole(in)
		if got == nil || len(got) != 0 {
			t.Errorf("ByRole(%#v) = %#v, want an empty non-nil map", in, got)
		}
	}
}

func TestVerifyMergeLabels(t *testing.T) {
	defaults := map[string]string{"team": "platform", "tier": "standard", "backup": "daily"}
	host := map[string]string{"tier": "gold", "backup": "", "zone": "a"}
	got := waves.MergeLabels(defaults, host)
	want := map[string]string{"team": "platform", "tier": "gold", "zone": "a"}
	if !maps.Equal(got, want) {
		t.Errorf("MergeLabels = %v, want %v", got, want)
	}
	if !maps.Equal(defaults, map[string]string{"team": "platform", "tier": "standard", "backup": "daily"}) {
		t.Errorf("MergeLabels modified defaults: %v", defaults)
	}
	if !maps.Equal(host, map[string]string{"tier": "gold", "backup": "", "zone": "a"}) {
		t.Errorf("MergeLabels modified the host labels: %v", host)
	}
	got["new"] = "x"
	if _, ok := defaults["new"]; ok {
		t.Errorf("writing to MergeLabels' result changed defaults")
	}

	for _, tt := range []struct {
		d, h, want map[string]string
	}{
		{nil, map[string]string{"a": "1"}, map[string]string{"a": "1"}},
		{map[string]string{"a": "1"}, nil, map[string]string{"a": "1"}},
		{nil, nil, map[string]string{}},
		{nil, map[string]string{"a": ""}, map[string]string{}},
	} {
		got := waves.MergeLabels(tt.d, tt.h)
		if got == nil || !maps.Equal(got, tt.want) {
			t.Errorf("MergeLabels(%v, %v) = %#v, want %v (non-nil)", tt.d, tt.h, got, tt.want)
		}
	}
}

func TestVerifyDesiredReplicas(t *testing.T) {
	cfg := map[string]int{"web": 0, "db": 3, "cache": 1}
	for _, tt := range []struct {
		cfg  map[string]int
		role string
		want int
	}{
		{cfg, "web", 0},
		{cfg, "db", 3},
		{cfg, "cache", 1},
		{cfg, "queue", waves.DefaultReplicas},
		{nil, "web", waves.DefaultReplicas},
	} {
		if got := waves.DesiredReplicas(tt.cfg, tt.role); got != tt.want {
			t.Errorf("DesiredReplicas(%v, %q) = %d, want %d", tt.cfg, tt.role, got, tt.want)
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

pass "waves builds, is formatted and vetted, and passes every test."
