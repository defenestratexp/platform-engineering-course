#!/usr/bin/env bash
# Objective pass/fail for s2-pod-health-report. No self-grading.
#
# Runs solve.py (or solve.sh) against the hidden cases built by gen.py and
# compares the sha256 of its output with the hashes below. Only hashes live
# here, never expected output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample-n3 55b93854372d7b56181e8ea2660ffc6632010d6b05a5ec90522b0a3a4f74d664
empty-list cfd09664f083fd3a2e38c01889ee3363bb44bc27e9a5f9811ceb1f1eea74c0d5
all-healthy 1ca608774109bec7c840c6682af0a911d93da15db8f6d9809ebfe3433204d2f4
edge-n3 3ade12e98e9c0e99b0848798fa851861ab32e942744d6a7b9e5d132ea57f15a8
edge-n0 42c621cfa900e336da4b958b275f17cdc0de14280da9fb8774f1b8050f93cf4d
big-n5 f5440a7774ced68ac3a0894d9fd06d96348c8166f5395befd50e76fda5a87b26
big-n100 0bc719765271d0e3417ffb5f4b5ba961416834fa239ace1ce65f751179476850
HASHES
