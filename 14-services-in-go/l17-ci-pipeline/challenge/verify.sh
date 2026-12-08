#!/usr/bin/env bash
# l17 verify: an offline review of the CI workflow in work/.github/workflows. No GitHub,
# no registry: check_workflow.py parses the YAML and checks what the pipeline would do
# (what runs on a pull request, what pushes, how the image is tagged and recorded, who
# gets which token). Then it runs the same vet and unit tests locally, so you know the
# test job would pass. actionlint is run too if it's installed.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "PyYAML is not installed (pip install pyyaml, or your distro's python3-yaml)."
[ -f "$NB_WORK/Dockerfile" ] || fail "there is no work/Dockerfile for the pipeline to build."

info "reviewing work/.github/workflows"
if ! python3 -I "$DRILL_DIR/check_workflow.py" "$NB_WORK" >"$NB_TMP/review" 2>&1; then
    sed 's/^/    - /' "$NB_TMP/review" >&2
    fail "the workflow review found $(wc -l <"$NB_TMP/review") problem(s)."
fi

if command -v actionlint >/dev/null 2>&1; then
    info "actionlint"
    ( cd "$NB_WORK" && actionlint ) >"$NB_TMP/lint" 2>&1 || { sed 's/^/    /' "$NB_TMP/lint" | head -20 >&2; fail "actionlint reports problems."; }
else
    info "actionlint not installed; skipping it (not part of the grade)"
fi

info "go vet and go test -short, as the test job would run them (minus the database)"
cd "$NB_WORK"
export GOFLAGS="$(nb_goflags)"
go vet ./... >"$NB_TMP/vet" 2>&1 || { sed 's/^/    /' "$NB_TMP/vet" | head -20 >&2; fail "go vet fails: the test job would fail."; }
env -u NOTEBIN_TEST_DSN go test -short -count=1 ./... >"$NB_TMP/test" 2>&1 \
    || { grep -E -- '--- FAIL|FAIL|panic' "$NB_TMP/test" | head -20 | sed 's/^/    /' >&2; fail "go test fails: the test job would fail."; }
pass "the pipeline tests first, builds on every change, pushes a SHA-tagged image only from main and records its digest."
