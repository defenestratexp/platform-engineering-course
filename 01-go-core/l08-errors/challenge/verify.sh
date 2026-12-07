#!/usr/bin/env bash
# Grades the rollout module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the starter's _test.go files are put back in the copy (put your own tests in other
#      _test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra tests, written below, are added as an external test package in triage/, so they
#      use only the exported API of registry, deploy and triage
#   4. go test -race must pass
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
for f in registry/registry_test.go deploy/deploy_test.go triage/triage_test.go; do
    mkdir -p "$T/$(dirname "$f")"
    cp "$DRILL_DIR/starter/$f" "$T/$f"
done
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/triage/zz_verify_test.go" <<'GO'
package triage_test

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"

	"example.com/rollout/deploy"
	"example.com/rollout/registry"
	"example.com/rollout/triage"
)

type vTimeout struct{ t bool }

func (e vTimeout) Error() string { return fmt.Sprintf("timeout=%v", e.t) }
func (e vTimeout) Timeout() bool { return e.t }

func vHTTP(code int) error {
	return fmt.Errorf("call api: %w", &registry.HTTPError{Method: "GET", URL: "https://api.example.com/x", StatusCode: code})
}

func TestVerifyClassify(t *testing.T) {
	for _, tt := range []struct {
		name string
		err  error
		want triage.Class
	}{
		{"nil", nil, triage.OK},
		{"plain", errors.New("odd"), triage.Page},
		{"not found", fmt.Errorf("a: %w", fmt.Errorf("b: %w", registry.ErrNotFound)), triage.Fail},
		{"500", vHTTP(500), triage.Retry},
		{"503", vHTTP(503), triage.Retry},
		{"429", vHTTP(429), triage.Retry},
		{"408", vHTTP(408), triage.Retry},
		{"400", vHTTP(400), triage.Fail},
		{"404 http", vHTTP(404), triage.Fail},
		{"422", vHTTP(422), triage.Fail},
		{"401", vHTTP(401), triage.Page},
		{"403", vHTTP(403), triage.Page},
		{"302 unknown", vHTTP(302), triage.Page},
		{"bare http 503", &registry.HTTPError{StatusCode: 503}, triage.Retry},
		{"deadline", fmt.Errorf("x: %w", context.DeadlineExceeded), triage.Retry},
		{"canceled unknown", fmt.Errorf("x: %w", context.Canceled), triage.Page},
		{"timeout true", fmt.Errorf("x: %w", vTimeout{true}), triage.Retry},
		{"timeout false", fmt.Errorf("x: %w", vTimeout{false}), triage.Page},
		{"url timeout", &url.Error{Op: "Head", URL: "https://r.example.com", Err: context.DeadlineExceeded}, triage.Retry},
		{"rollback", fmt.Errorf("x: %w", deploy.ErrRollbackFailed), triage.Page},
		{"hook", fmt.Errorf("x: %w", deploy.ErrHookPanicked), triage.Page},
		{"step 503", &deploy.StepError{Target: "a", Step: "apply", Err: vHTTP(503)}, triage.Retry},
		{"join 503 401", errors.Join(vHTTP(503), vHTTP(401)), triage.Page},
		{"join 401 503", errors.Join(vHTTP(401), vHTTP(503)), triage.Page},
		{"join 503 500", errors.Join(vHTTP(503), vHTTP(500)), triage.Retry},
		{"join 503 notfound", errors.Join(vHTTP(503), registry.ErrNotFound), triage.Fail},
		{"join nil 503", errors.Join(nil, vHTTP(503)), triage.Retry},
		{"join 503 unknown", errors.Join(vHTTP(503), errors.New("odd")), triage.Page},
		{"wrapped join", fmt.Errorf("rollout: %w", errors.Join(vHTTP(503), vHTTP(502))), triage.Retry},
		{"nested join", errors.Join(vHTTP(503), fmt.Errorf("t: %w", errors.Join(vHTTP(500), vHTTP(403)))), triage.Page},
		{"multi %w", fmt.Errorf("%w and %w", registry.ErrNotFound, vTimeout{true}), triage.Fail},
		{"step rollback", &deploy.StepError{Target: "a", Step: "apply",
			Err: fmt.Errorf("%w (then %w: %w)", vHTTP(503), deploy.ErrRollbackFailed, errors.New("x"))}, triage.Page},
	} {
		if got := triage.Classify(tt.err); got != tt.want {
			t.Errorf("%s: Classify(%v) = %v, want %v", tt.name, tt.err, got, tt.want)
		}
	}
}

type vDoer struct {
	status int
	err    error
}

func (d vDoer) Do(req *http.Request) (*http.Response, error) {
	if d.err != nil {
		return nil, &url.Error{Op: "Head", URL: req.URL.String(), Err: d.err}
	}
	h := http.Header{}
	h.Set("Docker-Content-Digest", "sha256:0123")
	return &http.Response{StatusCode: d.status, Header: h, Body: io.NopCloser(strings.NewReader("")), Request: req}, nil
}

func vRollout(d vDoer, targets ...deploy.Target) *deploy.Rollout {
	return &deploy.Rollout{
		Image: "payments", Tag: "2.7.1",
		Resolver: &registry.Client{BaseURL: "https://registry.example.com", HTTP: d},
		Targets:  targets,
	}
}

func vTarget(name string, applyErr, rbErr error, applied *[]string) deploy.Target {
	t := deploy.Target{Name: name, Apply: func(ctx context.Context, digest string) error {
		*applied = append(*applied, name)
		return applyErr
	}}
	if rbErr != nil {
		t.Rollback = func(ctx context.Context) error { return rbErr }
	}
	return t
}

func TestVerifyResolveFailures(t *testing.T) {
	for _, tt := range []struct {
		name string
		d    vDoer
		want triage.Class
	}{
		{"404", vDoer{status: 404}, triage.Fail},
		{"503", vDoer{status: 503}, triage.Retry},
		{"401", vDoer{status: 401}, triage.Page},
		{"timeout", vDoer{err: context.DeadlineExceeded}, triage.Retry},
	} {
		var applied []string
		err := vRollout(tt.d, vTarget("eu-1", nil, nil, &applied)).Run(context.Background())
		if err == nil {
			t.Errorf("%s: Run returned nil", tt.name)
			continue
		}
		if !strings.Contains(err.Error(), "payments:2.7.1") {
			t.Errorf("%s: Run error %q does not name the image as payments:2.7.1", tt.name, err)
		}
		if got := triage.Classify(err); got != tt.want {
			t.Errorf("%s: Classify(Run error %q) = %v, want %v", tt.name, err, got, tt.want)
		}
		if len(applied) != 0 {
			t.Errorf("%s: targets were applied although resolve failed", tt.name)
		}
	}
	err := vRollout(vDoer{status: 404}).Run(context.Background())
	if !errors.Is(err, registry.ErrNotFound) {
		t.Errorf("Run after a 404: %v does not wrap registry.ErrNotFound", err)
	}
	err = vRollout(vDoer{status: 502}).Run(context.Background())
	var he *registry.HTTPError
	if !errors.As(err, &he) || he.StatusCode != 502 {
		t.Errorf("Run after a 502: %v does not wrap a *registry.HTTPError with status 502", err)
	}
}

func TestVerifyHappyPathIsNil(t *testing.T) {
	var applied []string
	err := vRollout(vDoer{status: 200},
		vTarget("eu-1", nil, nil, &applied), vTarget("eu-2", nil, nil, &applied), vTarget("us-1", nil, nil, &applied),
	).Run(context.Background())
	if err != nil {
		t.Fatalf("Run with healthy targets returned a non-nil error (dynamic type %T)", err)
	}
	if len(applied) != 3 {
		t.Fatalf("applied to %v, want all three targets", applied)
	}
}

func TestVerifyMixedTargets(t *testing.T) {
	var applied []string
	err := vRollout(vDoer{status: 200},
		vTarget("edge-a", vHTTP(503), nil, &applied),
		vTarget("edge-b", nil, nil, &applied),
		vTarget("edge-c", vHTTP(401), nil, &applied),
	).Run(context.Background())
	if err == nil {
		t.Fatal("Run returned nil with two failing targets")
	}
	if len(applied) != 3 {
		t.Errorf("applied to %v, want all three (a failure must not stop later targets)", applied)
	}
	for _, n := range []string{"edge-a", "edge-c"} {
		if !strings.Contains(err.Error(), n) {
			t.Errorf("Run error %q does not name failing target %s", err, n)
		}
	}
	if got := triage.Classify(err); got != triage.Page {
		t.Errorf("503 on one target and 401 on another: Classify = %v, want page", got)
	}

	applied = nil
	err = vRollout(vDoer{status: 200},
		vTarget("edge-a", vHTTP(503), nil, &applied),
		vTarget("edge-b", vHTTP(500), nil, &applied),
	).Run(context.Background())
	if got := triage.Classify(err); got != triage.Retry {
		t.Errorf("503 and 500: Classify(%v) = %v, want retry", err, got)
	}
}

func TestVerifyRollbackFailed(t *testing.T) {
	var applied []string
	err := vRollout(vDoer{status: 200},
		vTarget("db-proxy", vHTTP(503), errors.New("old replica set is gone"), &applied),
	).Run(context.Background())
	if !errors.Is(err, deploy.ErrRollbackFailed) || !strings.Contains(fmt.Sprint(err), "db-proxy") {
		t.Errorf("failed rollback: %v should wrap ErrRollbackFailed and name db-proxy", err)
	}
	if got := triage.Classify(err); got != triage.Page {
		t.Errorf("failed rollback: Classify = %v, want page", got)
	}
}

func TestVerifyHookPanic(t *testing.T) {
	var applied []string
	r := vRollout(vDoer{status: 200},
		vTarget("eu-1", nil, nil, &applied), vTarget("eu-2", nil, nil, &applied), vTarget("us-1", nil, nil, &applied))
	r.PreHook = func(target, digest string) error {
		if target == "eu-2" {
			panic("quota-lookup-42 exploded")
		}
		return nil
	}
	var err error
	func() {
		defer func() {
			if p := recover(); p != nil {
				t.Fatalf("Run panicked: %v", p)
			}
		}()
		err = r.Run(context.Background())
	}()
	if !errors.Is(err, deploy.ErrHookPanicked) {
		t.Fatalf("Run returned %v, want an error wrapping ErrHookPanicked", err)
	}
	for _, s := range []string{"eu-2", "quota-lookup-42 exploded"} {
		if !strings.Contains(err.Error(), s) {
			t.Errorf("hook panic error %q does not contain %q", err, s)
		}
	}
	if strings.Join(applied, ",") != "eu-1,us-1" {
		t.Errorf("applied to %v, want eu-1 and us-1 only", applied)
	}
	if got := triage.Classify(err); got != triage.Page {
		t.Errorf("hook panic: Classify = %v, want page", got)
	}

	applied = nil
	r.PreHook = func(target, digest string) error { panic(fmt.Errorf("hook bug in %s", target)) }
	func() {
		defer func() {
			if p := recover(); p != nil {
				t.Fatalf("Run panicked when every hook panicked: %v", p)
			}
		}()
		err = r.Run(context.Background())
	}()
	if len(applied) != 0 || !errors.Is(err, deploy.ErrHookPanicked) {
		t.Errorf("every hook panicked: applied %v, err %v", applied, err)
	}
}
GO

info "go test -race (your tests, the starter's tests, and the verify tests)"
if ! go test -race -count=1 ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|\S+\.go:[0-9]+:[0-9]+:)' "$T/.out" | head -n 30 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "errors are wrapped, classified and contained; rollouts fail the right way."
