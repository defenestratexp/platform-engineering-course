#!/usr/bin/env bash
# l14 verify: runs YOUR test suite. go vet; go test -race -short (unit, handler,
# end-to-end and fake-backed tests, no database); coverage of cmd/web; then the
# integration tests against the lab's notebin_test database. It never reads your test
# source.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_cmd gcc "go test -race needs cgo and a C compiler."
require_db
cd "$NB_WORK" || unrunnable "cannot cd to work/"
export GOFLAGS="$(nb_goflags)"

info "go vet ./..."
go vet ./... >"$NB_TMP/vet" 2>&1 || { sed 's/^/    /' "$NB_TMP/vet" | head -20 >&2; fail "go vet reports problems."; }

info "go test -race -short ./... (no database)"
out=$(env -u NOTEBIN_TEST_DSN go test -race -short -count=1 -v ./... 2>&1); rc=$?
[ $rc -eq 0 ] || { echo "$out" | grep -E -- '--- FAIL|FAIL|panic|_test.go:[0-9]+' | head -30 | sed 's/^/    /' >&2; fail "go test -race -short ./... fails."; }
runs=$(echo "$out" | grep -c '^ *=== RUN')
[ "$runs" -ge 25 ] || fail "only $runs tests and sub-tests ran; the suite needs more breadth (unit, handler, end-to-end, fakes)."
echo "$out" | grep -q -- '--- SKIP' || fail "nothing was skipped under -short; the integration tests should skip."
echo "$out" | grep -qE '^=== RUN +TestPing' || fail "no test called TestPing... ran."
echo "$out" | grep -qE 'DATA RACE' && fail "the race detector found a data race."

info "coverage of ./cmd/web"
env -u NOTEBIN_TEST_DSN go test -short -count=1 -coverprofile="$NB_TMP/cover.out" ./cmd/web >/dev/null 2>&1 \
    || fail "go test ./cmd/web fails."
pct=$(go tool cover -func="$NB_TMP/cover.out" | awk '/^total:/ {sub("%","",$3); print int($3)}')
[ "${pct:-0}" -ge 60 ] || fail "cmd/web statement coverage is ${pct:-0}%; get it to 60% or more."

info "integration tests against notebin_test"
[ -d internal/models ] || fail "there is no internal/models package to run integration tests in."
out=$(NOTEBIN_TEST_DSN="$(nb_test_dsn)" go test -count=1 -v ./internal/models/... 2>&1); rc=$?
[ $rc -eq 0 ] || { echo "$out" | grep -E -- '--- FAIL|FAIL|panic|_test.go:[0-9]+' | head -30 | sed 's/^/    /' >&2; fail "the integration tests fail against the test database."; }
echo "$out" | grep -q -- '--- SKIP' && fail "integration tests still skip with NOTEBIN_TEST_DSN set and no -short."
echo "$out" | grep -q -- '--- PASS' || fail "no integration tests ran in ./internal/models."
left=$("$NB_DB" root -N -B -e "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='notebin_test'")
[ "${left:-0}" -eq 0 ] || fail "the integration tests left $left table(s) behind in notebin_test: clean up in t.Cleanup."
pass "vet clean, $runs tests pass under -race, cmd/web coverage ${pct}%, integration tests pass and clean up."
