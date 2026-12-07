#!/usr/bin/env bash
# Objective pass/fail for p2-go-sdk-client. Works on a scratch copy of $SHIPIT_SDK_DIR.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../lib/sdk.sh"
require_go
[ -f "$SHIPIT_SDK_DIR/go.mod" ] || unrunnable "no go.mod in $SHIPIT_SDK_DIR. Create the module there, or export SHIPIT_SDK_DIR."
grep -qE '^module go\.example\.com/shipit$' "$SHIPIT_SDK_DIR/go.mod" \
    || fail "go.mod must declare 'module go.example.com/shipit' (the acceptance test imports that path)."
grep -qE '^[[:space:]]*(tool[[:space:]]+)?github\.com/oapi-codegen/oapi-codegen/v2/cmd/oapi-codegen$' \
    <(sed -n '/^tool/,/^)/p' "$SHIPIT_SDK_DIR/go.mod") \
    || fail "go.mod has no tool directive for oapi-codegen: the generator's version must be pinned in go.mod, not installed by hand."
grep -rqs --include='*.go' '^//go:generate .*oapi-codegen' "$SHIPIT_SDK_DIR" \
    || fail "no //go:generate line runs oapi-codegen: 'go generate ./...' must rebuild the client."
grep -rlqs --include='*.go' '^// Code generated .* DO NOT EDIT\.$' "$SHIPIT_SDK_DIR" \
    || fail "no generated Go file found (oapi-codegen marks them 'Code generated ... DO NOT EDIT.')."
ls "$SHIPIT_SDK_DIR"/*_test.go >/dev/null 2>&1 || fail "no tests of your own in the module root."

W=$(scratch_copy "$SHIPIT_SDK_DIR" sdk)
cd "$W" || unrunnable "scratch copy failed"
go mod download >/dev/null 2>&1 || unrunnable "go mod download failed (network?). Run it yourself to see why."
step "gofmt -l is clean"        bash -c '[ -z "$(gofmt -l $(git ls-files "*.go" 2>/dev/null || find . -name "*.go"))" ]'
step "go vet ./..."             go vet ./...
step "go generate ./... runs"   go generate ./...
diff -rq -x .git "$SHIPIT_SDK_DIR" "$W" >"$SDK_TMP/gen.diff" 2>&1 \
    || { cat "$SDK_TMP/gen.diff" >&2; fail "go generate changed files: the generated client is out of date with the spec. Regenerate and commit."; }
step "your own tests pass"      go test -count=1 ./...
cp "$DRILL_DIR/acceptance_test.go" "$W/zz_acceptance_test.go"
step "acceptance tests pass"    go test -count=1 -run '^TestAcceptance' -v .
pass "the SDK meets the contract, its generator is pinned, and the generated code is current."
