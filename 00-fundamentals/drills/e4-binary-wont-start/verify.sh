#!/usr/bin/env bash
# Objective pass/fail for e4-binary-wont-start. No self-grading.
#
# Asserts the SYMPTOM is gone: the nightly job, run the way cron runs it (empty
# environment, as root), exits 0 and prints a reconcile report produced by the 2.x
# library. Any viable fix passes (loader config, a link, an rpath, the job wrapper).
#
# It also asserts that the box is the same box (same container: no rebuild or
# "reinstall"), and that MY-NOTES.md shows the evidence was read with ldd and readelf.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
C=e4-ledger-host

want=$(cat "$DRILL_DIR/.state/container-id" 2>/dev/null) || unrunnable "no drill state - run ./setup.sh."
got=$(docker inspect -f '{{.Id}}' "$C" 2>/dev/null) || unrunnable "container $C is gone - run ./setup.sh."
[ "$want" = "$got" ] || fail "$C is not the box setup.sh built. Fix the box you were given; don't rebuild it."
[ "$(docker inspect -f '{{.State.Running}}' "$C")" = true ] || fail "$C is not running (docker start $C)."

out=$(docker exec "$C" env -i /usr/local/bin/nightly-reconcile 2>&1); rc=$?
info "nightly-reconcile exit $rc: $(printf '%s' "$out" | head -n1)"
[ $rc -eq 0 ] || fail "the nightly job still fails (exit $rc): $out"
printf '%s' "$out" | grep -Eq '^libinv 2\.[0-9.]+: invctl reconciled [0-9]+ items' \
    || fail "the job ran but did not print a 2.x reconcile report: $out"

ver=$(docker exec "$C" env -i /opt/invctl/bin/invctl --version 2>&1) || fail "invctl --version fails from an empty environment: $ver"
case "$ver" in *"libinv 2."*) ;; *) fail "invctl is not running against the 2.x library: $ver" ;; esac

N="$DRILL_DIR/MY-NOTES.md"
grep -qi 'ldd' "$N" || fail "MY-NOTES.md has no ldd evidence. Paste what ldd showed, before and after."
grep -qi 'readelf' "$N" || fail "MY-NOTES.md has no readelf evidence (NEEDED / SONAME / version needs)."
grep -q 'libinv\.so\.2' "$N" || fail "MY-NOTES.md never names the library that could not be loaded."
pass "the nightly job runs on the same box: $out"
