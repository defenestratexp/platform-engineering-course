#!/usr/bin/env bash
# Grades the collect module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original test files from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package
#      (collect_test), so they can only use the exported API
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
cp "$DRILL_DIR/starter/collect_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

# Constraints must be narrow, not just permissive: each of these programs must FAIL to
# compile because a type argument doesn't satisfy a constraint.
info "constraints reject what they should"
neg() {
    local desc=$1 body=$2
    mkdir -p "$T/zzneg"
    printf 'package main\n\nimport "example.com/collect"\n\nfunc main() {\n\t%s\n}\n' "$body" > "$T/zzneg/main.go"
    if go build -o /dev/null ./zzneg >"$T/.out" 2>&1; then
        rm -rf "$T/zzneg"
        fail "$desc compiles, but the contract says it must not. Tighten the constraint."
    fi
    if ! grep -q 'does not satisfy' "$T/.out"; then
        sed 's/^/    /' "$T/.out" >&2
        rm -rf "$T/zzneg"
        fail "$desc fails to compile, but not because of a constraint (see the error above)."
    fi
    rm -rf "$T/zzneg"
}
neg 'collect.Sum([]string{"a"})' '_ = collect.Sum([]string{"a"})'
neg 'collect.Sum([]bool{true})' '_ = collect.Sum([]bool{true})'
neg 'collect.Sum([]complex128{1})' '_ = collect.Sum([]complex128{1})'
neg 'collect.NewSet[[]int]()' '_ = collect.NewSet[[]int]()'
neg 'collect.NewSet[map[string]int]()' '_ = collect.NewSet[map[string]int]()'
neg 'collect.MaxOf([]bool{true})' '_, _ = collect.MaxOf([]bool{true})'
neg 'collect.Sorted(collect.NewSet(true))' '_ = collect.Sorted(collect.NewSet(true))'
neg 'collect.Sorted(collect.NewSet(struct{ A int }{1}))' '_ = collect.Sorted(collect.NewSet(struct{ A int }{1}))'

cat > "$T/zz_verify_test.go" <<'GO'
package collect_test

import (
	"maps"
	"math"
	"slices"
	"strings"
	"testing"

	"example.com/collect"
)

type (
	zzMillis int64
	zzBytes  uint64
	zzRatio  float32
	zzRegion string
	zzPort   uint16
)

type zzHost struct {
	Name   string
	Region zzRegion
	CPU    int
}

func TestVerifySum(t *testing.T) {
	if got := collect.Sum([]int{1, 2, 3}); got != 6 {
		t.Errorf("Sum(int) = %d", got)
	}
	if got := collect.Sum([]zzMillis{100, 250}); got != 350 {
		t.Errorf("Sum(Millis) = %d", got)
	}
	if got := collect.Sum([]zzBytes{1 << 40, 1 << 40}); got != 2<<40 {
		t.Errorf("Sum(Bytes) = %d", got)
	}
	if got := collect.Sum([]float64{0.5, 0.25}); got != 0.75 {
		t.Errorf("Sum(float64) = %v", got)
	}
	if got := collect.Sum([]zzRatio{0.5, 0.5}); got != 1 {
		t.Errorf("Sum(Ratio) = %v", got)
	}
	if got := collect.Sum([]int8{100, 27}); got != 127 {
		t.Errorf("Sum(int8) = %d", got)
	}
	if got := collect.Sum([]uint8{200, 50}); got != 250 {
		t.Errorf("Sum(uint8) = %d", got)
	}
	if got := collect.Sum([]zzPort{80, 443}); got != 523 {
		t.Errorf("Sum(Port) = %d", got)
	}
	_ = collect.Sum([]int16{1})
	_ = collect.Sum([]int32{1})
	_ = collect.Sum([]uint{1})
	_ = collect.Sum([]uint32{1})
	_ = collect.Sum([]uintptr{1})
	if got := collect.Sum[float64](nil); got != 0 {
		t.Errorf("Sum(nil) = %v, want 0", got)
	}
}

func TestVerifyMapFilter(t *testing.T) {
	hosts := []zzHost{{"web-1", "us-east", 4}, {"db-1", "eu-west", 16}, {"web-2", "us-east", 8}}
	names := collect.Map(hosts, func(h zzHost) string { return h.Name })
	if !slices.Equal(names, []string{"web-1", "db-1", "web-2"}) {
		t.Errorf("Map(name) = %q", names)
	}
	lens := collect.Map([]string{"a", "bb", ""}, func(s string) int { return len(s) })
	if !slices.Equal(lens, []int{1, 2, 0}) {
		t.Errorf("Map(len) = %v", lens)
	}
	if got := collect.Map([]int{}, func(i int) int { return i }); len(got) != 0 {
		t.Errorf("Map(empty) = %v", got)
	}

	in := []int{1, 2, 3, 4, 5, 6}
	even := collect.Filter(in, func(n int) bool { return n%2 == 0 })
	if !slices.Equal(even, []int{2, 4, 6}) {
		t.Errorf("Filter(even) = %v", even)
	}
	if !slices.Equal(in, []int{1, 2, 3, 4, 5, 6}) {
		t.Errorf("Filter modified its input: %v", in)
	}
	even = append(even, 100)
	even[0] = -1
	if !slices.Equal(in, []int{1, 2, 3, 4, 5, 6}) {
		t.Errorf("changing Filter's result modified the input: %v", in)
	}
	big := collect.Filter(hosts, func(h zzHost) bool { return h.CPU >= 8 })
	if len(big) != 2 || big[0].Name != "db-1" || big[1].Name != "web-2" {
		t.Errorf("Filter(CPU >= 8) = %v", big)
	}
	if got := collect.Filter([]string{"x"}, func(string) bool { return false }); len(got) != 0 {
		t.Errorf("Filter(none) = %q", got)
	}
}

func TestVerifyGroupBy(t *testing.T) {
	hosts := []zzHost{{"web-1", "us-east", 4}, {"db-1", "eu-west", 16}, {"web-2", "us-east", 8}}
	got := collect.GroupBy(hosts, func(h zzHost) zzRegion { return h.Region })
	if len(got) != 2 || len(got["us-east"]) != 2 || got["us-east"][1].Name != "web-2" || got["eu-west"][0].Name != "db-1" {
		t.Errorf("GroupBy(region) = %v", got)
	}
	byLen := collect.GroupBy([]string{"a", "bb", "cc", "d"}, func(s string) int { return len(s) })
	want := map[int][]string{1: {"a", "d"}, 2: {"bb", "cc"}}
	if !maps.EqualFunc(byLen, want, slices.Equal[[]string]) {
		t.Errorf("GroupBy(len) = %v, want %v", byLen, want)
	}
	if g := collect.GroupBy([]int(nil), func(i int) int { return i }); g == nil || len(g) != 0 {
		t.Errorf("GroupBy(nil) = %#v, want an empty non-nil map", g)
	}
}

func TestVerifyMaxOf(t *testing.T) {
	if v, ok := collect.MaxOf([]int{3, 9, -2, 9, 4}); v != 9 || !ok {
		t.Errorf("MaxOf(ints) = %v, %v", v, ok)
	}
	if v, ok := collect.MaxOf([]int{-5, -3, -9}); v != -3 || !ok {
		t.Errorf("MaxOf(negatives) = %v, %v", v, ok)
	}
	if v, ok := collect.MaxOf([]zzRegion{"eu-west", "us-east", "ap-south"}); v != "us-east" || !ok {
		t.Errorf("MaxOf(regions) = %v, %v", v, ok)
	}
	if v, ok := collect.MaxOf([]float64{1.5, math.Inf(1), 2}); !math.IsInf(v, 1) || !ok {
		t.Errorf("MaxOf(floats) = %v, %v", v, ok)
	}
	if v, ok := collect.MaxOf([]string{}); v != "" || ok {
		t.Errorf("MaxOf(empty) = %q, %v, want \"\", false", v, ok)
	}
	if v, ok := collect.MaxOf[zzMillis](nil); v != 0 || ok {
		t.Errorf("MaxOf(nil) = %v, %v, want 0, false", v, ok)
	}
}

func TestVerifySet(t *testing.T) {
	s := collect.NewSet[zzRegion]()
	if s.Len() != 0 || s.Has("us-east") {
		t.Errorf("empty set: Len %d", s.Len())
	}
	s.Add("us-east", "eu-west", "us-east")
	s.Add()
	if s.Len() != 2 || !s.Has("eu-west") {
		t.Errorf("after Add: Len %d, Has(eu-west) %v", s.Len(), s.Has("eu-west"))
	}
	s.Remove("us-east")
	s.Remove("never-there")
	if s.Len() != 1 || s.Has("us-east") {
		t.Errorf("after Remove: Len %d, Has(us-east) %v", s.Len(), s.Has("us-east"))
	}

	var zero collect.Set[string]
	if zero.Len() != 0 || zero.Has("x") {
		t.Errorf("zero Set is not empty")
	}
	zero.Remove("x")
	zero.Add("x", "y")
	if zero.Len() != 2 || !zero.Has("y") {
		t.Errorf("zero Set after Add: Len %d", zero.Len())
	}

	a := collect.NewSet(1, 2, 3)
	b := collect.NewSet(3, 4)
	u := a.Union(b)
	if got := collect.Sorted(u); !slices.Equal(got, []int{1, 2, 3, 4}) {
		t.Errorf("Union = %v, want [1 2 3 4]", got)
	}
	if a.Len() != 3 || b.Len() != 2 {
		t.Errorf("Union modified its inputs: a %d, b %d", a.Len(), b.Len())
	}
	u.Add(99)
	if a.Has(99) || b.Has(99) {
		t.Errorf("the set returned by Union shares storage with an input")
	}

	type key struct {
		Region zzRegion
		Port   zzPort
	}
	ks := collect.NewSet(key{"us-east", 443}, key{"us-east", 443}, key{"us-east", 80})
	if ks.Len() != 2 {
		t.Errorf("struct-key set Len = %d, want 2", ks.Len())
	}

	words := collect.NewSet(strings.Fields("delta alpha charlie bravo alpha")...)
	if got := collect.Sorted(words); !slices.Equal(got, []string{"alpha", "bravo", "charlie", "delta"}) {
		t.Errorf("Sorted(words) = %q", got)
	}
	if got := collect.Sorted(collect.NewSet[float64]()); len(got) != 0 {
		t.Errorf("Sorted(empty) = %v", got)
	}
	got := collect.Sorted(words)
	got[0] = "zzz"
	if !words.Has("alpha") || words.Has("zzz") {
		t.Errorf("changing Sorted's result changed the set")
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

pass "collect builds, its constraints are right, and it passes every test."
