#!/usr/bin/env bash
# Objective pass/fail for g2-gha-workflow-defects. No self-grading.
#
# Static review drill: there is no GitHub here, so the grade is an inspection of the
# workflow files under repo/.github/workflows (check_workflows.py). It asserts the
# OUTCOME - any layout passes (one file or several, job conditions or separate
# triggers) as long as:
#   - no job runs pull-request code with the base repository's secrets
#   - no attacker-controlled event text is expanded inside a shell script
#   - no long-lived AWS keys; the deploy gets short-lived credentials by role
#   - third-party actions are pinned to a full commit SHA
#   - the token is least-privilege, declared explicitly
#   - tests still run on pull requests, and the deploy still runs on push to main
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (apt install python3-yaml)."
[ -d "$DRILL_DIR/repo" ] || unrunnable "repo/ is missing - run ./setup.sh first."
out=$(python3 "$DRILL_DIR/check_workflows.py" "$DRILL_DIR/repo") || { printf '%s\n' "$out" >&2; exit 1; }
pass "the workflow is safe to merge, tests run on pull requests and deploys still work."
