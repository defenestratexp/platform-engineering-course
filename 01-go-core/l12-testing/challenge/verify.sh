#!/usr/bin/env bash
# Grades YOUR TESTS for the canary package in work/. Everything runs on temporary copies:
#   1. the original canary.go, http.go and go.mod from starter/ are put back (you test the
#      package; you don't change it)
#   2. gofmt, go vet, and go test -race must pass, with at least 80% statement coverage
#   3. mutation testing: for each mutant below, one small change is made to a fresh copy of
#      the package. Each change breaks a rule in the contract. Your tests must FAIL on every
#      mutant. A mutant your tests pass is a bug they would let through.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
B="$T/base"; mkdir -p "$B" && cp -R "$W/." "$B/"
cp "$DRILL_DIR/starter/canary.go" "$DRILL_DIR/starter/http.go" "$DRILL_DIR/starter/go.mod" "$B/"
cd "$B"
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

ls ./*_test.go >/dev/null 2>&1 || fail "there are no _test.go files in work/."

info "gofmt, go vet"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

info "go test -race on the real package (must pass)"
go test -race -count=1 -timeout 120s -coverprofile="$T/cover.out" ./... >"$T/.out" 2>&1 \
    || { grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic)' "$T/.out" | head -n 25 | sed 's/^/    /' >&2; fail "your tests fail on the correct package. Fix the tests, not the package."; }
cov=$(go tool cover -func="$T/cover.out" 2>/dev/null | awk '/^total:/ {sub("%","",$3); print $3}')
[ -n "$cov" ] || unrunnable "could not read the coverage report."
awk -v c="$cov" 'BEGIN { exit !(c >= 80) }' || fail "statement coverage is ${cov}%, want at least 80%. (go test -cover, then go tool cover -html)"
info "coverage ${cov}%"

# mutant <file> <description> <exact line text to find> <replacement>
survivors=()
n=0
mutant() {
    local file=$1 desc=$2 from=$3 to=$4 dir
    n=$((n + 1)); dir="$T/m$n"
    cp -R "$B" "$dir"
    FROM="$from" TO="$to" awk '
        BEGIN { from = ENVIRON["FROM"]; to = ENVIRON["TO"]; done = 0 }
        { i = index($0, from) }
        i > 0 && !done { $0 = substr($0, 1, i - 1) to substr($0, i + length(from)); done = 1 }
        { print }
        END { if (!done) exit 3 }' "$B/$file" >"$dir/$file" \
        || unrunnable "mutant $n could not be applied (the starter file changed?)."
    ( cd "$dir" && go build ./... ) >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "mutant $n does not compile; this is a bug in verify.sh."; }
    if ( cd "$dir" && go test -count=1 -timeout 60s ./... ) >"$T/m$n.out" 2>&1; then
        survivors+=("$desc")
        info "mutant $n survived"
    else
        info "mutant $n killed"
    fi
}

info "mutation testing"
mutant canary.go "Decide: a delta exactly equal to MaxErrorRateDelta rolls back" \
    'if delta > p.MaxErrorRateDelta {' 'if delta >= p.MaxErrorRateDelta {'
mutant canary.go "Decide: MinRequests is enforced only for the canary" \
    'if baseline.Requests < p.MinRequests || canary.Requests < p.MinRequests {' 'if canary.Requests < p.MinRequests {'
mutant canary.go "Decide: exactly MinRequests requests still waits" \
    'if baseline.Requests < p.MinRequests || canary.Requests < p.MinRequests {' 'if baseline.Requests <= p.MinRequests || canary.Requests <= p.MinRequests {'
mutant canary.go "Decide: the baseline's stats are not validated" \
    'validate("baseline", baseline)' 'validate("baseline", Stats{})'
mutant canary.go "Decide: one more error than requests is accepted as valid" \
    'if s.Errors > s.Requests {' 'if s.Errors > s.Requests+1 {'
mutant canary.go "Decide: a canary much better than its baseline is rolled back" \
    'delta := rate(canary) - rate(baseline)' 'delta := max(rate(canary)-rate(baseline), rate(baseline)-rate(canary))'
mutant canary.go "Decide: a deployment with zero requests counts as 100% errors" \
    'return 0' 'return 1'
mutant canary.go "Evaluate: the baseline's stats are fetched with the wrong deployment name" \
    'b, err := src.Stats(ctx, baseline)' 'b, err := src.Stats(ctx, canary)'
mutant canary.go "Evaluate: a source error for the canary is not wrapped" \
    'return Wait, fmt.Errorf("stats for %s: %w", canary, err)' 'return Wait, fmt.Errorf("stats for %s: %v", canary, err)'
mutant http.go "HTTPSource: the deployment name is not escaped correctly in the query string" \
    'url.QueryEscape(deployment)' 'url.PathEscape(deployment)'
mutant http.go "HTTPSource: a non-200 status below 500 is treated as a stats answer" \
    'if resp.StatusCode != http.StatusOK {' 'if resp.StatusCode >= 500 {'
mutant http.go "HTTPSource: the Accept header is wrong" \
    'req.Header.Set("Accept", "application/json")' 'req.Header.Set("Accept", "*/*")'

if [ ${#survivors[@]} -gt 0 ]; then
    printf '  your tests PASSED on %d of %d broken versions of the package:\n' "${#survivors[@]}" "$n" >&2
    for s in "${survivors[@]}"; do printf '    - %s\n' "$s" >&2; done
    fail "some mutants survived. Write a test that pins down each rule above."
fi

pass "your tests pass on the real package and catch all $n broken versions."
