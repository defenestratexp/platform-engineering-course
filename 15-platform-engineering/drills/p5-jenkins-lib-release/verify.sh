#!/usr/bin/env bash
# Objective pass/fail for p5-jenkins-lib-release. Reads tags v1.0.0 and v1.1.0 of
# $JENKINS_LIB_DIR (your jenkins-shared-lib clone), exports each to a scratch dir, and runs:
# the acceptance test (old API at both tags, new API at v1.1.0), your `make test`, your
# tests against two wrong Ntfy implementations (they must fail), and the release docs.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../lib/sdk.sh"
require_docker
require_cmd git; require_cmd make
IMG=groovy:4.0-jdk21
docker image inspect $IMG >/dev/null 2>&1 || docker pull -q $IMG >/dev/null 2>&1 || unrunnable "can't pull $IMG."
git -C "$JENKINS_LIB_DIR" rev-parse --git-dir >/dev/null 2>&1 || unrunnable "$JENKINS_LIB_DIR is not a git repo (export JENKINS_LIB_DIR)."
for t in v1.0.0 v1.1.0; do
    git -C "$JENKINS_LIB_DIR" rev-parse -q --verify "refs/tags/$t" >/dev/null || fail "no tag $t in $JENKINS_LIB_DIR."
done
NT=src/com/example/platform/Ntfy.groovy

export_tag() { local d="$SDK_TMP/$1"; mkdir -p "$d"; git -C "$JENKINS_LIB_DIR" archive "$1" | tar -x -C "$d"; printf '%s\n' "$d"; }
accept() { # accept <dir> <old|new>
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$1:/library:ro" -v "$DRILL_DIR/acceptance.groovy:/t/acceptance.groovy:ro" \
        $IMG groovy -cp /library/src /t/acceptance.groovy /library "$2"
}

OLD=$(export_tag v1.0.0); NEW=$(export_tag v1.1.0)
step "v1.0.0: the v1 API behaves as it always did"   accept "$OLD" old
step "v1.1.0: the v1 API still works (no breaking change in a minor)" accept "$NEW" old
step "v1.1.0: notifyOn, the deprecation shim, and input errors" accept "$NEW" new

[ -f "$NEW/Makefile" ] && grep -q '^test:' "$NEW/Makefile" || fail "v1.1.0 has no Makefile with a 'test' target."
ls "$NEW"/test/*.groovy "$NEW"/test/**/*.groovy >/dev/null 2>&1 || ls -R "$NEW/test" 2>/dev/null | grep -q '\.groovy$' \
    || fail "v1.1.0 has no tests under test/."
step "v1.1.0: make test passes" make -C "$NEW" test
for m in always-true mode-ignored; do
    M="$SDK_TMP/mut-$m"; cp -a "$NEW" "$M"; cp "$DRILL_DIR/stubs/$m.groovy" "$M/$NT"
    if make -C "$M" test >"$SDK_TMP/mut.log" 2>&1; then
        fail "your tests PASS with a wrong Ntfy (stubs/$m.groovy) in place: they don't test what the library promises."
    fi
    info "ok: your tests catch stubs/$m.groovy"
done

CL="$NEW/CHANGELOG.md"
[ -f "$CL" ] || fail "no CHANGELOG.md at v1.1.0."
for v in 1.1.0 1.0.0; do grep -qE "^## \[$v\] - [0-9]{4}-[0-9]{2}-[0-9]{2}" "$CL" || fail "CHANGELOG.md has no '## [$v] - YYYY-MM-DD' heading."; done
awk '/^## \[/{on=index($0,"## [1.1.0]")==1; next} on' "$CL" | awk '/^### /{on=($0 ~ /^### Deprecated/)} on' | grep -q onlyOnStatusChange \
    || fail "CHANGELOG 1.1.0 needs a '### Deprecated' entry for onlyOnStatusChange."
grep -q notifyOn "$NEW/vars/notifyJenkinsBuild.txt" && grep -qi deprecated "$NEW/vars/notifyJenkinsBuild.txt" \
    || fail "vars/notifyJenkinsBuild.txt (the Pipeline Syntax help) must document notifyOn and say onlyOnStatusChange is deprecated."
grep -qE "@Library\('jenkins-shared-lib@v?1(\.[0-9]+)*'\)" "$NEW/README.md" \
    || fail "README.md should show consumers pinning a version, e.g. @Library('jenkins-shared-lib@v1.1.0') _"
info "ok: CHANGELOG, step help and README"
pass "v1.1.0 adds notifyOn without breaking a v1.0.0 Jenkinsfile, warns on the old flag, and its tests catch real bugs."
