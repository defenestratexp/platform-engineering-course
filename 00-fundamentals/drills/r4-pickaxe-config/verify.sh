#!/usr/bin/env bash
# Objective pass/fail for r4-pickaxe-config. No self-grading.
#
# Checks answers.txt against sha256 hashes of the normalised answers (never the answers
# themselves), and that MY-NOTES.md records the git commands that produced them.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
REPO="$DRILL_DIR/work/checkout-svc"
[ -d "$REPO/.git" ] || unrunnable "no drill repo - run ./setup.sh."
python3 "$DRILL_DIR/../../../lib/gitrepo.py" check-answers "$DRILL_DIR/answers.txt" "$REPO" <<'HASHES'
commit commit bb119acb171b1d0f1650744624e5f4c4517275119ccb92823811b42b2aa905c9
author text d4b591b552b5f4e7f1b65e98515f3d9ec04b7b75f5437ae7a247a4a42ca073b6
incident text 21362b165b8f5a8563fe53549db3955b53892cc400efa78a409a2557749cb08f
previous int 0f8eb4b72b6e0c9e88b388eb967b49e067ef1004bf07bffc22c3acb13b43580a
value-changes int d4735e3a265e16eee03f59718b9b5d03019c07d8b6c51f90da3a666eec13ab35
HASHES
rc=$?
[ $rc -eq 2 ] && unrunnable "the answer checker could not run."
[ $rc -eq 0 ] || fail "answers.txt is wrong or incomplete (see above)."
n=$(grep -c 'git ' "$DRILL_DIR/MY-NOTES.md" 2>/dev/null || true)
[ "${n:-0}" -ge 3 ] || fail "every answer is right, but MY-NOTES.md has ${n:-0} git command lines. Write down the command behind each answer (at least 3); that is what you will say in the interview."
pass "every answer matches."
