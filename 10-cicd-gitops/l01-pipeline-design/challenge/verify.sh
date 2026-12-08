#!/usr/bin/env bash
# l01 verify, offline. There is no GitHub here, so the grade is a static review
# of work/.github (check_pipeline.py). It asserts properties of the result; any
# layout passes as long as:
#   - pull requests still run `make test` and a no-push image build, and the
#     required check reports on every pull request
#   - no job runs pull request code with the base repository's secrets or token
#   - third-party actions are pinned to full commit SHAs (workflows and the
#     composite action)
#   - the token is least-privilege: read-only at the top, writes only where used
#   - the cloud is reached with OIDC (workload identity federation), not a key
#   - the release builds the image once and deploys that digest to staging, then
#     production (in the production environment), one deploy at a time, never
#     cancelled halfway
# If actionlint is installed it must also be clean; if it isn't, that part is
# skipped and the grade rests on the checks above.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or apt install python3-yaml)."
[ -d "$DRILL_DIR/work/.github" ] || unrunnable "work/.github is missing - run ./setup.sh first."

out=$(python3 "$DRILL_DIR/check_pipeline.py" "$DRILL_DIR/work") || {
    n=$(printf '%s\n' "$out" | grep -c .)
    printf '%s\n' "$out" | head -1 | sed 's/^/  /' >&2
    [ "$n" -gt 1 ] && info "...and $((n - 1)) more finding(s)."
    fail "the pipeline isn't ready to merge."
}
if command -v actionlint >/dev/null 2>&1; then
    lint=$(cd "$DRILL_DIR/work" && actionlint -shellcheck= -pyflakes= 2>&1) \
        || { printf '%s\n' "$lint" | head -20 >&2; fail "actionlint reports problems in the workflows."; }
    info "actionlint: clean"
else
    info "actionlint not installed: skipped (optional; https://github.com/rhysd/actionlint)"
fi
pass "the pipeline builds once, promotes a digest, and holds up to a security review"
