#!/usr/bin/env bash
# Grades the diskcheck module in work/. Everything runs on a temporary copy, so your files are
# never changed:
#   1. the original test files from starter/ are put back in the copy
#      (put your own extra tests in other *_test.go files)
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. extra test cases, written below, are added as an external test package
#      (diskcheck_test), so they can only use the exported API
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
cp "$DRILL_DIR/starter/diskcheck_test.go" "$T/"
cd "$T"

info "go build"
go build ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "the module does not build."; }

info "gofmt"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

info "go vet"
go vet ./... >"$T/.out" 2>&1 || { sed 's/^/    /' "$T/.out" >&2; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package diskcheck_test

import (
	"math"
	"strings"
	"testing"
	"unicode/utf8"

	"example.com/diskcheck"
)

const (
	zzKiB = uint64(1) << 10
	zzGiB = uint64(1) << 30
	zzTiB = uint64(1) << 40
)

func TestVerifyUsedPercent(t *testing.T) {
	for _, tt := range []struct {
		used, total uint64
		want        float64
	}{
		{0, 100, 0},
		{1, 3, 100.0 / 3},
		{50, 200, 25},
		{999, 1000, 99.9},
		{150 * zzGiB, 100 * zzGiB, 150},
		{5, 0, 0},
		{math.MaxUint64 / 2, math.MaxUint64, 50},
	} {
		got := diskcheck.UsedPercent(tt.used, tt.total)
		if math.Abs(got-tt.want) > 1e-6 {
			t.Errorf("UsedPercent(%d, %d) = %v, want %v", tt.used, tt.total, got, tt.want)
		}
	}
}

func TestVerifyFreeBytes(t *testing.T) {
	for _, tt := range []struct{ used, total, want uint64 }{
		{0, 100, 100},
		{40, 100, 60},
		{100, 100, 0},
		{101, 100, 0},
		{math.MaxUint64, 1, 0},
		{0, math.MaxUint64, math.MaxUint64},
	} {
		if got := diskcheck.FreeBytes(tt.used, tt.total); got != tt.want {
			t.Errorf("FreeBytes(%d, %d) = %d, want %d", tt.used, tt.total, got, tt.want)
		}
	}
}

func TestVerifySeverityOrder(t *testing.T) {
	var zero diskcheck.Severity
	if zero != diskcheck.OK {
		t.Errorf("the zero Severity is %s, want OK", diskcheck.SeverityName(zero))
	}
	if !(diskcheck.OK < diskcheck.Warning && diskcheck.Warning < diskcheck.Critical) {
		t.Errorf("severities are not ordered OK < Warning < Critical")
	}
	for _, tt := range []struct {
		in   []diskcheck.Severity
		want diskcheck.Severity
	}{
		{nil, diskcheck.OK},
		{[]diskcheck.Severity{diskcheck.OK, diskcheck.OK}, diskcheck.OK},
		{[]diskcheck.Severity{diskcheck.OK, diskcheck.Warning, diskcheck.OK}, diskcheck.Warning},
		{[]diskcheck.Severity{diskcheck.Warning, diskcheck.Critical, diskcheck.OK}, diskcheck.Critical},
	} {
		if got := diskcheck.Worst(tt.in...); got != tt.want {
			t.Errorf("Worst(%v) = %s, want %s", tt.in, diskcheck.SeverityName(got), diskcheck.SeverityName(tt.want))
		}
	}
	for pct, want := range map[float64]diskcheck.Severity{
		0: diskcheck.OK, 79.99: diskcheck.OK, 80: diskcheck.Warning,
		94.9: diskcheck.Warning, 95: diskcheck.Critical, 140: diskcheck.Critical,
	} {
		if got := diskcheck.Classify(pct); got != want {
			t.Errorf("Classify(%v) = %s, want %s", pct, diskcheck.SeverityName(got), diskcheck.SeverityName(want))
		}
	}
}

func TestVerifyFormatBytes(t *testing.T) {
	for _, tt := range []struct {
		in   uint64
		want string
	}{
		{0, "0 B"},
		{1023, "1023 B"},
		{1024, "1.0 KiB"},
		{1536, "1.5 KiB"},
		{2*zzGiB - 1, "2.0 GiB"},
		{3 * zzGiB, "3.0 GiB"},
		{4 * zzGiB, "4.0 GiB"},
		{20 * zzGiB, "20.0 GiB"},
		{5*zzTiB + zzTiB/2, "5.5 TiB"},
		{1 << 50, "1.0 PiB"},
		{math.MaxUint64, "16.0 EiB"},
	} {
		if got := diskcheck.FormatBytes(tt.in); got != tt.want {
			t.Errorf("FormatBytes(%d) = %q, want %q", tt.in, got, tt.want)
		}
	}
}

func TestVerifyShortLabel(t *testing.T) {
	for _, tt := range []struct {
		in   string
		max  int
		want string
	}{
		{"/var", 10, "/var"},
		{"/var/log", 8, "/var/log"},
		{"/var/log/x", 8, "/var/lo…"},
		{"/données", 8, "/données"},
		{"/srv/données", 11, "/srv/donné…"},
		{"/srv/données", 7, "/srv/d…"},
		{"/日本語/ログ", 5, "/日本語…"},
		{"/日本語/ログ", 7, "/日本語/ログ"},
		{"/mnt", 1, "…"},
	} {
		got := diskcheck.ShortLabel(tt.in, tt.max)
		if got != tt.want {
			t.Errorf("ShortLabel(%q, %d) = %q, want %q", tt.in, tt.max, got, tt.want)
		}
		if !utf8.ValidString(got) {
			t.Errorf("ShortLabel(%q, %d) returned invalid UTF-8 %q", tt.in, tt.max, got)
		}
	}
}

func TestVerifySummary(t *testing.T) {
	for _, tt := range []struct {
		mount       string
		used, total uint64
		want        string
	}{
		{"/", 10 * zzGiB, 100 * zzGiB, "/ 10% used, 90.0 GiB free [OK]"},
		{"/var", 81 * zzGiB, 100 * zzGiB, "/var 81% used, 19.0 GiB free [WARNING]"},
		{"/data", 4*zzTiB - zzGiB, 4 * zzTiB, "/data 99% used, 1.0 GiB free [CRITICAL]"},
		{"/thin", 130 * zzGiB, 100 * zzGiB, "/thin 130% used, 0 B free [CRITICAL]"},
		{"/tmp", 2 * zzKiB, 3 * zzKiB, "/tmp 66% used, 1.0 KiB free [OK]"},
		{"/empty", 0, 0, "/empty 0% used, 0 B free [OK]"},
	} {
		got := diskcheck.Summary(tt.mount, tt.used, tt.total)
		if got != tt.want {
			t.Errorf("Summary(%q, %d, %d) = %q, want %q", tt.mount, tt.used, tt.total, got, tt.want)
		}
		if strings.ContainsRune(got, utf8.RuneError) {
			t.Errorf("Summary(%q, ...) contains a replacement character: %q", tt.mount, got)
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

pass "diskcheck builds, is formatted and vetted, and passes every test."
