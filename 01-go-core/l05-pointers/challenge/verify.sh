#!/usr/bin/env bash
# Grades the patch module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original test files from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package
#      (patch_test), so they can only use the exported API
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
cp "$DRILL_DIR/starter/patch_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package patch_test

import (
	"maps"
	"testing"

	"example.com/patch"
)

func zzBase() patch.Deployment {
	return patch.Deployment{
		Image:    "registry.example.com/web:1.4.0",
		Replicas: 3,
		Paused:   true,
		Labels:   map[string]string{"team": "platform", "tier": "gold"},
	}
}

func zzEqual(a, b patch.Deployment) bool {
	return a.Image == b.Image && a.Replicas == b.Replicas && a.Paused == b.Paused &&
		len(a.Labels) == len(b.Labels) && maps.Equal(a.Labels, b.Labels)
}

func TestVerifyPtr(t *testing.T) {
	n := 5
	p := patch.Ptr(n)
	if p == nil || *p != 5 {
		t.Fatalf("Ptr(5) = %v", p)
	}
	*p = 6
	if n != 5 {
		t.Errorf("Ptr returned a pointer to the caller's variable, want a copy")
	}
	if s := patch.Ptr("x"); *s != "x" {
		t.Errorf("Ptr(\"x\") = %q", *s)
	}
	if patch.Ptr(1) == patch.Ptr(1) {
		t.Errorf("two calls to Ptr returned the same pointer")
	}
	var _ *bool = patch.Ptr(false)
}

func TestVerifyDecodeAndApply(t *testing.T) {
	for _, tt := range []struct {
		body string
		want func(d *patch.Deployment)
	}{
		{`{}`, func(d *patch.Deployment) {}},
		{`{"replicas": 0}`, func(d *patch.Deployment) { d.Replicas = 0 }},
		{`{"replicas": 12}`, func(d *patch.Deployment) { d.Replicas = 12 }},
		{`{"replicas": null}`, func(d *patch.Deployment) {}},
		{`{"paused": false}`, func(d *patch.Deployment) { d.Paused = false }},
		{`{"paused": true}`, func(d *patch.Deployment) {}},
		{`{"image": "registry.example.com/web:1.5.0"}`, func(d *patch.Deployment) { d.Image = "registry.example.com/web:1.5.0" }},
		{`{"labels": null}`, func(d *patch.Deployment) {}},
		{`{"labels": {}}`, func(d *patch.Deployment) {}},
		{`{"labels": {"tier": "silver"}}`, func(d *patch.Deployment) { d.Labels["tier"] = "silver" }},
		{`{"labels": {"tier": null}}`, func(d *patch.Deployment) { delete(d.Labels, "tier") }},
		{`{"labels": {"zone": ""}}`, func(d *patch.Deployment) { d.Labels["zone"] = "" }},
		{`{"labels": {"missing": null}}`, func(d *patch.Deployment) {}},
		{`{"replicas": 1, "paused": false, "labels": {"team": null, "env": "prod"}}`, func(d *patch.Deployment) {
			d.Replicas, d.Paused = 1, false
			delete(d.Labels, "team")
			d.Labels["env"] = "prod"
		}},
	} {
		p, err := patch.Decode([]byte(tt.body))
		if err != nil {
			t.Errorf("Decode(%s) error: %v", tt.body, err)
			continue
		}
		want := zzBase()
		tt.want(&want)
		d := zzBase()
		got := patch.Apply(d, p)
		if !zzEqual(got, want) {
			t.Errorf("Apply(base, %s) = %+v, want %+v", tt.body, got, want)
		}
		if !zzEqual(d, zzBase()) {
			t.Errorf("Apply(base, %s) modified its input: %+v", tt.body, d)
		}
		got.Labels["added-later"] = "x"
		if _, ok := d.Labels["added-later"]; ok {
			t.Errorf("Apply(base, %s) returned a Labels map shared with the input", tt.body)
		}
	}
}

func TestVerifyDecodeRejects(t *testing.T) {
	for _, body := range []string{
		``,
		`not json`,
		`[]`,
		`{"replicas": -1}`,
		`{"replicas": "3"}`,
		`{"replicas": 1.5}`,
		`{"image": ""}`,
		`{"imagee": "web:2"}`,
		`{"labels": {"": "x"}}`,
		`{"paused": "yes"}`,
		`{"replicas": 1} {"replicas": 2}`,
	} {
		if p, err := patch.Decode([]byte(body)); err == nil {
			t.Errorf("Decode(%s) = %+v, want an error", body, p)
		}
	}
}

func TestVerifyApplyStructPatch(t *testing.T) {
	d := patch.Deployment{Image: "a:1"}
	got := patch.Apply(d, patch.Patch{
		Replicas: patch.Ptr(2),
		Labels:   map[string]*string{"team": patch.Ptr("sre"), "gone": nil},
	})
	want := patch.Deployment{Image: "a:1", Replicas: 2, Labels: map[string]string{"team": "sre"}}
	if !zzEqual(got, want) {
		t.Errorf("Apply(nil-label deployment, patch) = %+v, want %+v", got, want)
	}
	if d.Labels != nil {
		t.Errorf("Apply modified the input deployment's Labels")
	}
	got = patch.Apply(zzBase(), patch.Patch{})
	if !zzEqual(got, zzBase()) {
		t.Errorf("Apply(base, Patch{}) = %+v, want base", got)
	}
}

func TestVerifyApplyAll(t *testing.T) {
	ds := []patch.Deployment{zzBase(), zzBase(), {Image: "b:1", Replicas: 1}}
	shared := ds[0].Labels
	patch.ApplyAll(ds, patch.Patch{Replicas: patch.Ptr(0), Labels: map[string]*string{"drained": patch.Ptr("true")}})
	for i, d := range ds {
		if d.Replicas != 0 || d.Labels["drained"] != "true" {
			t.Errorf("after ApplyAll, ds[%d] = %+v, want replicas 0 and drained=true", i, d)
		}
	}
	if ds[2].Image != "b:1" {
		t.Errorf("ApplyAll changed ds[2].Image to %q", ds[2].Image)
	}
	_ = shared
	patch.ApplyAll(nil, patch.Patch{Replicas: patch.Ptr(1)})
}

func TestVerifyScale(t *testing.T) {
	d := zzBase()
	if err := patch.Scale(&d, 2); err != nil || d.Replicas != 5 {
		t.Errorf("Scale(+2) = %v, replicas %d; want nil, 5", err, d.Replicas)
	}
	if err := patch.Scale(&d, -5); err != nil || d.Replicas != 0 {
		t.Errorf("Scale(-5) = %v, replicas %d; want nil, 0", err, d.Replicas)
	}
	if err := patch.Scale(&d, -1); err == nil || d.Replicas != 0 {
		t.Errorf("Scale(-1) from 0 = %v, replicas %d; want an error and replicas unchanged at 0", err, d.Replicas)
	}
	if err := patch.Scale(nil, 1); err == nil {
		t.Errorf("Scale(nil, 1) = nil, want an error")
	}
	var dp *patch.Deployment
	if err := patch.Scale(dp, 0); err == nil {
		t.Errorf("Scale(typed nil, 0) = nil, want an error")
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

pass "patch builds, is formatted and vetted, and passes every test."
