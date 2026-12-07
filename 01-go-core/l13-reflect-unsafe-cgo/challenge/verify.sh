#!/usr/bin/env bash
# Grades the envconfig package in work/. Everything runs on a temporary copy:
#   1. cmd/showconfig is restored from starter/; gofmt, go vet, go test -race
#   2. no package in the module may import "unsafe" or "C" (cgo)
#   3. extra tests, written below, are added as an external test package (envconfig_test)
#   4. showconfig is built with CGO_ENABLED=0 and run with a controlled environment
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
mkdir -p "$T/src/cmd/showconfig" && cp "$DRILL_DIR/starter/cmd/showconfig/main.go" "$T/src/cmd/showconfig/main.go"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

info "imports: no unsafe, no cgo"
imports=$(go list -f '{{.ImportPath}}: {{join .Imports " "}} {{join .TestImports " "}}' ./... 2>&1) || fail "go list failed."
bad=$(echo "$imports" | grep -E '(^|: | )(unsafe|C)( |$)')
[ -z "$bad" ] || fail "a package imports unsafe or C:
$(echo "$bad" | sed 's/^/    /')"

cat > "$T/src/zz_verify_test.go" <<'GO'
package envconfig_test

import (
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"example.com/envconfig"
)

func vEnv(m map[string]string) func(string) (string, bool) {
	return func(k string) (string, bool) {
		v, ok := m[k]
		return v, ok
	}
}

type vAll struct {
	S       string        `env:"V_S"`
	B       bool          `env:"V_B"`
	I       int           `env:"V_I"`
	I64     int64         `env:"V_I64"`
	D       time.Duration `env:"V_D"`
	L       []string      `env:"V_L"`
	Untag   string
	Keep    int           `env:"V_KEEP"`
	Def     string        `env:"V_DEF" default:"fallback"`
	DefD    time.Duration `env:"V_DEFD" default:"1m30s"`
	ReqDef  int           `env:"V_REQDEF" required:"true" default:"7"`
	EmptyOK string        `env:"V_EMPTY" default:"not-used"`
}

func TestVerifyFill(t *testing.T) {
	c := vAll{Untag: "untouched", Keep: 42}
	err := envconfig.Load(&c, vEnv(map[string]string{
		"V_S": "hello", "V_B": "true", "V_I": "-12", "V_I64": "9000000000", "V_D": "90s",
		"V_L": " eu-west-1, us-east-2 ,, ap-south-1 ", "V_EMPTY": "",
	}))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	want := vAll{S: "hello", B: true, I: -12, I64: 9000000000, D: 90 * time.Second,
		L: []string{"eu-west-1", "us-east-2", "ap-south-1"}, Untag: "untouched", Keep: 42,
		Def: "fallback", DefD: 90 * time.Second, ReqDef: 7, EmptyOK: ""}
	if c.S != want.S || c.B != want.B || c.I != want.I || c.I64 != want.I64 || c.D != want.D ||
		!slices.Equal(c.L, want.L) || c.Untag != want.Untag || c.Keep != want.Keep ||
		c.Def != want.Def || c.DefD != want.DefD || c.ReqDef != want.ReqDef || c.EmptyOK != want.EmptyOK {
		t.Fatalf("Load filled\n  %+v\nwant\n  %+v", c, want)
	}
}

func TestVerifyEmptyList(t *testing.T) {
	var c struct {
		L []string `env:"V_L"`
	}
	if err := envconfig.Load(&c, vEnv(map[string]string{"V_L": " , ,"})); err != nil || len(c.L) != 0 {
		t.Fatalf("V_L=' , ,': got %q, %v; want an empty list", c.L, err)
	}
}

func TestVerifyInvalidTargets(t *testing.T) {
	var nilPtr *vAll
	n := 3
	for _, dst := range []any{nil, vAll{}, &n, nilPtr, "x"} {
		if err := envconfig.Load(dst, vEnv(nil)); !errors.Is(err, envconfig.ErrInvalidTarget) {
			t.Errorf("Load(%T) = %v, want ErrInvalidTarget", dst, err)
		}
	}
	var unexp struct {
		hidden string `env:"V_HIDDEN"`
	}
	err := envconfig.Load(&unexp, vEnv(map[string]string{"V_HIDDEN": "x"}))
	if !errors.Is(err, envconfig.ErrInvalidTarget) || !strings.Contains(err.Error(), "hidden") {
		t.Errorf("unexported tagged field: %v, want ErrInvalidTarget naming the field", err)
	}
	_ = unexp.hidden
	var unsup struct {
		Ratio   float64 `env:"V_RATIO"`
		Workers int32   `env:"V_WORKERS"`
	}
	err = envconfig.Load(&unsup, vEnv(map[string]string{"V_RATIO": "0.5", "V_WORKERS": "1"}))
	if !errors.Is(err, envconfig.ErrInvalidTarget) || !strings.Contains(err.Error(), "Ratio") || !strings.Contains(err.Error(), "Workers") {
		t.Errorf("unsupported field types: %v, want ErrInvalidTarget naming each field", err)
	}
}

func TestVerifyAllProblemsAtOnce(t *testing.T) {
	var c struct {
		Token   string        `env:"V_TOKEN" required:"true"`
		Region  string        `env:"V_REGION" required:"true"`
		Port    int           `env:"V_PORT"`
		Timeout time.Duration `env:"V_TIMEOUT"`
		Debug   bool          `env:"V_DEBUG"`
	}
	err := envconfig.Load(&c, vEnv(map[string]string{
		"V_PORT": "hunter2-not-a-port", "V_TIMEOUT": "5", "V_DEBUG": "yes-s3cr3t",
	}))
	if !errors.Is(err, envconfig.ErrMissing) || !errors.Is(err, envconfig.ErrParse) {
		t.Fatalf("Load = %v; want an error wrapping both ErrMissing and ErrParse", err)
	}
	msg := err.Error()
	for _, name := range []string{"V_TOKEN", "V_REGION", "V_PORT", "V_TIMEOUT", "V_DEBUG"} {
		if !strings.Contains(msg, name) {
			t.Errorf("error %q does not name %s", msg, name)
		}
	}
	for _, secret := range []string{"hunter2", "s3cr3t"} {
		if strings.Contains(msg, secret) {
			t.Errorf("error %q leaks the value of a variable (%s); values may be secrets", msg, secret)
		}
	}
}

func TestVerifyParseErrors(t *testing.T) {
	var c struct {
		I          int           `env:"V_I"`
		I64        int64         `env:"V_I64"`
		BadDefault time.Duration `env:"V_BD" default:"forever"`
	}
	err := envconfig.Load(&c, vEnv(map[string]string{"V_I": "", "V_I64": "9223372036854775808"}))
	if err == nil {
		t.Fatal("Load accepted an empty int, an int64 overflow and a bad default")
	}
	for _, name := range []string{"V_I", "V_I64", "V_BD"} {
		if !strings.Contains(err.Error(), name) {
			t.Errorf("error %v does not name %s", err, name)
		}
	}
	if !errors.Is(err, envconfig.ErrParse) {
		t.Errorf("error %v does not wrap ErrParse", err)
	}
}

func TestVerifyOSEnvironment(t *testing.T) {
	t.Setenv("V_FROM_OS", "from-os")
	var c struct {
		X string `env:"V_FROM_OS"`
	}
	if err := envconfig.Load(&c, nil); err != nil || c.X != "from-os" {
		t.Fatalf("Load with nil lookup: %q, %v; want the value from the process environment", c.X, err)
	}
}
GO

info "go test -race (your tests and the verify tests)"
if ! go test -race -count=1 ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|\S+\.go:[0-9]+:[0-9]+:)' "$T/.out" | head -n 30 | sed 's/^/    /' >&2
    fail "go test fails."
fi

info "showconfig: static build and runs"
CGO_ENABLED=0 go build -o "$T/showconfig" ./cmd/showconfig >"$T/.out" 2>&1 || { show "$T/.out"; fail "CGO_ENABLED=0 go build ./cmd/showconfig failed."; }
go version -m "$T/showconfig" | grep -q 'CGO_ENABLED=0' || fail "showconfig was not built with cgo disabled."
env -i PATH=/usr/bin:/bin SHOW_REGIONS="eu-west-1, us-east-2,," SHOW_API_TOKEN=abc123 SHOW_DEBUG=1 "$T/showconfig" >"$T/so" 2>"$T/se" \
    || { show "$T/se"; fail "showconfig with a valid environment exited non-zero."; }
want=$'listen: :8080\nreplicas: 2\ntimeout: 5s\ndebug: true\nregions: eu-west-1,us-east-2\napi_token: 6 characters'
[ "$(cat "$T/so")" = "$want" ] || fail "showconfig printed:
$(sed 's/^/    /' "$T/so")
  want:
$(echo "$want" | sed 's/^/    /')"
env -i PATH=/usr/bin:/bin SHOW_REPLICAS=many-tok3n "$T/showconfig" >"$T/so" 2>"$T/se" && fail "showconfig with required variables missing exited 0."
for n in SHOW_REGIONS SHOW_API_TOKEN SHOW_REPLICAS; do
    grep -q "$n" "$T/se" || fail "showconfig's error output does not name $n:
$(sed 's/^/    /' "$T/se")"
done
grep -q 'tok3n' "$T/se" && fail "showconfig's error output contains the value of SHOW_REPLICAS; never print values, they may be secrets."

pass "envconfig fills structs by reflection, reports every problem without leaking values, and the tool builds static."
