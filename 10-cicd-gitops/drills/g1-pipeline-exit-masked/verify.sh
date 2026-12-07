#!/usr/bin/env bash
# Objective pass/fail for g1-pipeline-exit-masked. No self-grading.
#
# Runs YOUR workspace/pipeline.sh against fresh copies of the stage scripts (from
# template/, so editing the stand-ins cannot pass), once per scenario:
#   all stages succeed  -> exit 0, every stage ran, deploy ran
#   lint fails          -> non-zero exit, no deploy
#   tests fail          -> non-zero exit, no deploy
#   migration fails     -> non-zero exit, no deploy
# Each failure mode is exercised on its own, so fixing one or two of them does not pass.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd bash
P="$DRILL_DIR/workspace/pipeline.sh"
[ -f "$P" ] || unrunnable "workspace/pipeline.sh is missing - run ./setup.sh first."

# run_case <ENV=VALUE...>: sets RC to the pipeline's exit code; stage markers land in $T/marks.
run_case() {
    T=$(mktemp -d); mkdir -p "$T/marks"
    cp -r "$DRILL_DIR/template/scripts" "$T/scripts"
    cp "$P" "$T/pipeline.sh"
    ( cd "$T" && env STAGE_MARKS="$T/marks" "$@" bash ./pipeline.sh ) >"$T/out" 2>&1 </dev/null
    RC=$?
}
cleanup() { [ -n "${T:-}" ] && rm -rf "$T"; }

run_case DRILL_CASE=ok; rc=$RC
for s in lint tests migrate deploy; do
    [ -f "$T/marks/$s.ran" ] || { cleanup; fail "with every stage passing, the $s stage never ran. The pipeline has to still do its job."; }
done
[ "$rc" = 0 ] || { cleanup; fail "with every stage passing, the pipeline exits $rc. A clean build has to be green."; }
cleanup

for c in "LINT_FAILS=1:lint fails" "TESTS_FAIL=1:the tests fail" "MIGRATION_FAILS=1:the migration fails"; do
    var=${c%%:*}; what=${c#*:}
    run_case "$var"; rc=$RC
    deployed=no; [ -f "$T/marks/deploy.ran" ] && deployed=yes
    cleanup
    [ "$rc" != 0 ] || fail "when $what, the pipeline still exits 0 - the build goes green."
    [ "$deployed" = no ] || fail "when $what, the pipeline exits $rc but deploys first."
done
pass "every failing stage turns the build red and stops the deploy, and a clean build is still green."
