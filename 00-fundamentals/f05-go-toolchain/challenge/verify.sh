#!/usr/bin/env bash
# Grades the span module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original span_test.go and example_test.go from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package (span_test),
#      so they can only use the exported API
#   4. go test must pass, and the module must cross-compile for another OS and architecture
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
cp "$DRILL_DIR/starter/span_test.go" "$DRILL_DIR/starter/example_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package span_test

import (
	"errors"
	"math"
	"strconv"
	"strings"
	"testing"
	"time"

	"example.com/span"
)

const vDay = 24 * time.Hour

func TestVerifyParseValid(t *testing.T) {
	for in, want := range map[string]time.Duration{
		"01h":               time.Hour,
		"0d0h":              0,
		"0w":                0,
		"1w0d":              7 * vDay,
		"100000h":           100000 * time.Hour,
		"86400s":            vDay,
		"1d1s":              vDay + time.Second,
		"15250w":            15250 * 7 * vDay,
		"9223372036s":       9223372036 * time.Second,
		"15250w1d23h47m16s": time.Duration(math.MaxInt64).Truncate(time.Second),
	} {
		got, err := span.Parse(in)
		if err != nil {
			t.Errorf("Parse(%q) error: %v", in, err)
		} else if got != want {
			t.Errorf("Parse(%q) = %v, want %v", in, got, want)
		}
	}
}

func TestVerifyParseInvalid(t *testing.T) {
	for _, in := range []string{
		"1H", "1W", " 1h", "1h ", "+1h", "1h1h", "1m1h", "1s1m", "1d1w",
		"h1", "1hh", "1h-", "1h2", "１h", "1_000s", "0x10s", "1e3s", "1h\n",
		"15251w", "15250w2d", "9223372037s", "99999999999999999999s",
	} {
		got, err := span.Parse(in)
		if err == nil {
			t.Errorf("Parse(%q) = %v, want an error", in, got)
			continue
		}
		if !errors.Is(err, span.ErrInvalid) {
			t.Errorf("Parse(%q) error %q does not wrap ErrInvalid", in, err)
		}
		if !strings.Contains(err.Error(), strconv.Quote(in)) {
			t.Errorf("Parse(%q) error %q does not quote the input (want it to contain %s)", in, err, strconv.Quote(in))
		}
	}
}

func TestVerifyFormat(t *testing.T) {
	for _, tt := range []struct {
		in   time.Duration
		want string
	}{
		{1500 * time.Millisecond, "1s"},
		{999 * time.Millisecond, "0s"},
		{-999 * time.Millisecond, "0s"},
		{-90 * time.Minute, "-1h30m"},
		{7*vDay + time.Second, "1w1s"},
		{14 * vDay, "2w"},
		{60 * time.Second, "1m"},
		{time.Duration(math.MaxInt64), "15250w1d23h47m16s"},
		{time.Duration(math.MinInt64), "-15250w1d23h47m16s"},
	} {
		if got := span.Format(tt.in); got != tt.want {
			t.Errorf("Format(%d) = %q, want %q", int64(tt.in), got, tt.want)
		}
	}
}

func TestVerifyRoundTrip(t *testing.T) {
	for s := int64(0); s < 3*7*86400; s += 997 {
		d := time.Duration(s)*time.Second + 123*time.Millisecond
		f := span.Format(d)
		got, err := span.Parse(f)
		if err != nil {
			t.Fatalf("Parse(Format(%v)) = Parse(%q): %v", d, f, err)
		}
		if want := d.Truncate(time.Second); got != want {
			t.Fatalf("Parse(Format(%v)) = %v via %q, want %v", d, got, f, want)
		}
	}
}
GO

info "go test (your tests, the starter's tests, and the verify cases)"
if ! go test -count=1 ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|\S+\.go:[0-9]+:[0-9]+:)' "$T/.out" | head -n 25 | sed 's/^/    /' >&2
    fail "go test fails."
fi

info "cross-compile: linux/arm64 and windows/amd64"
GOOS=linux GOARCH=arm64 go build -o /dev/null ./cmd/spanconv >"$T/.out" 2>&1 || fail "cross-compiling for linux/arm64 failed."
GOOS=windows GOARCH=amd64 go build -o /dev/null ./cmd/spanconv >"$T/.out" 2>&1 || fail "cross-compiling for windows/amd64 failed."

pass "span is formatted, vetted, passes every test and cross-compiles."
