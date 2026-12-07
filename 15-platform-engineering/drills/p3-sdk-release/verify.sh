#!/usr/bin/env bash
# Objective pass/fail for p3-sdk-release. Builds a file-system GOPROXY from the vX.Y.Z tags
# in $SHIPIT_SDK_DIR and builds the consumer modules in consumers/ against it, the way
# other teams would consume your releases. Your repo is only read.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../lib/sdk.sh"
require_go
require_cmd git
git -C "$SHIPIT_SDK_DIR" rev-parse --git-dir >/dev/null 2>&1 \
    || unrunnable "$SHIPIT_SDK_DIR is not a git repo. Finish p2 first, or export SHIPIT_SDK_DIR."

for t in v1.0.0 v1.1.0 v2.0.0; do
    git -C "$SHIPIT_SDK_DIR" rev-parse -q --verify "refs/tags/$t" >/dev/null || fail "no tag $t."
done

PROXY="$SDK_TMP/proxy"; mkdir -p "$PROXY"
(cd "$DRILL_DIR/../lib/modproxy" && GOFLAGS= go run . "$SHIPIT_SDK_DIR" "$PROXY") >"$SDK_TMP/proxy.log" 2>&1 \
    || { cat "$SDK_TMP/proxy.log" >&2; unrunnable "could not build the module proxy from your tags."; }
grep -v '@' "$SDK_TMP/proxy.log" | sed 's/^/  /' >&2
for mv in go.example.com/shipit@v1.0.0 go.example.com/shipit@v1.1.0 go.example.com/shipit/v2@v2.0.0; do
    grep -qx "$mv" "$SDK_TMP/proxy.log" || fail "$mv is not a module version: check the module line in go.mod at that tag (v2+ needs the /v2 suffix)."
done

# A clean module cache, so nothing you built locally can stand in for a release. Your own
# cache is still offered as a read-only proxy so third-party modules don't re-download.
USER_CACHE=$(go env GOMODCACHE)
export GOMODCACHE="$SDK_TMP/modcache" GOFLAGS=-modcacherw GONOSUMDB=go.example.com GOWORK=off
export GOPROXY="file://$PROXY,file://$USER_CACHE/cache/download,https://proxy.golang.org"
cp -a "$DRILL_DIR/consumers" "$SDK_TMP/consumers"
C="$SDK_TMP/consumers"

run_consumer() { # <dir> <expected stdout>
    local d=$1 want=$2 got
    (cd "$C/$d" && go mod tidy >"$SDK_TMP/$d.log" 2>&1 && go vet . >>"$SDK_TMP/$d.log" 2>&1) \
        || { tail -n 15 "$SDK_TMP/$d.log" >&2; fail "consumer '$d' does not build against your release."; }
    got=$(cd "$C/$d" && go run . 2>&1)
    [ "$got" = "$want" ] || fail "consumer '$d' printed '$got', want '$want': Version must match the tag."
    info "ok: consumer $d ($want)"
}

run_consumer v1.0 1.0.0
run_consumer v1.1 1.1.0
run_consumer v2   2.0.0

# v1.0.0 users upgrade to the newest v1: it must still build, and must not jump to v2.
(cd "$C/v1.0" && go get go.example.com/shipit@v1 >"$SDK_TMP/up.log" 2>&1) || { cat "$SDK_TMP/up.log" >&2; fail "go get go.example.com/shipit@v1 failed."; }
latest=$(cd "$C/v1.0" && go list -m -f '{{.Version}}' go.example.com/shipit)
case $latest in v1.*) ;; *) fail "go get @v1 resolved to $latest." ;; esac
run_consumer v1.0 "${latest#v}"

# The deprecation is visible to tools at the latest v1.
(cd "$C/v1.0" && go doc go.example.com/shipit WithMaxRetries 2>&1) | grep -q '^ *Deprecated: ' \
    || fail "at $latest, 'go doc go.example.com/shipit WithMaxRetries' has no 'Deprecated:' paragraph."
info "ok: WithMaxRetries is marked Deprecated at $latest"

# v2 removed it.
(cd "$C/v2-removed" && go mod tidy >/dev/null 2>&1; go build . >"$SDK_TMP/rm.log" 2>&1) \
    && fail "v2 still exports WithMaxRetries: a deprecated API is removed at the next major."
grep -q 'WithMaxRetries' "$SDK_TMP/rm.log" || { cat "$SDK_TMP/rm.log" >&2; fail "consumer v2-removed failed for another reason."; }
info "ok: v2 no longer has WithMaxRetries"

run_consumer both "1.1.0 2.0.0"

# The changelog, at the v2.0.0 tag (repo root, or v2/ if you used a major subdirectory).
CL=$(git -C "$SHIPIT_SDK_DIR" show v2.0.0:CHANGELOG.md 2>/dev/null || git -C "$SHIPIT_SDK_DIR" show v2.0.0:v2/CHANGELOG.md 2>/dev/null) \
    || fail "no CHANGELOG.md at v2.0.0."
section() { printf '%s\n' "$CL" | awk -v v="$1" '/^## \[/{on=index($0,"## ["v"]")==1; next} on'; }
for v in 2.0.0 1.1.0 1.0.0; do
    printf '%s\n' "$CL" | grep -qE "^## \[$v\] - [0-9]{4}-[0-9]{2}-[0-9]{2}" \
        || fail "CHANGELOG.md has no '## [$v] - YYYY-MM-DD' heading (Keep a Changelog format)."
done
section 1.1.0 | awk '/^### /{on=($0 ~ /^### Deprecated/)} on' | grep -q WithMaxRetries \
    || fail "CHANGELOG 1.1.0 has no '### Deprecated' entry naming WithMaxRetries."
section 2.0.0 | awk '/^### /{on=($0 ~ /^### Removed/)} on' | grep -q WithMaxRetries \
    || fail "CHANGELOG 2.0.0 has no '### Removed' entry naming WithMaxRetries."
info "ok: CHANGELOG.md"
pass "v1.0.0 → v1.1.0 kept compatibility, the deprecation is visible, and v2 is a separate module that removes it."
