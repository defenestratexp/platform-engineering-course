#!/usr/bin/env bash
# Objective pass/fail for r3-log-forensics. No self-grading.
#
# Checks answers.txt against sha256 hashes of the normalised answers (never the answers
# themselves), and that MY-NOTES.md records the git commands that produced them.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
REPO="$DRILL_DIR/work/payments"
[ -d "$REPO/.git" ] || unrunnable "no drill repo - run ./setup.sh."
python3 "$DRILL_DIR/../../../lib/gitrepo.py" check-answers "$DRILL_DIR/answers.txt" "$REPO" <<'HASHES'
commits int 44c8031cb036a7350d8b9b8603af662a4b9cdbd2f96e8d5de5af435c9c35da69
merges int 3fdba35f04dc8c462986c992bcf875546257113072a909c162f7e470e581e278
top-author text aa83825b5160322731420d8fb1d6e3ab4890ec8bccfaab0e8c0db9b1dc3efb02
top-author-commits int 785f3ec7eb32f30b90cd0fcf3657d388b5ff4297f2f9716ff66e9b69c05ddd09
most-commits-file text 12746aecf791a5e51a6ecdb59426360334658f99be6209dfc839f86f71f62ec3
most-churn-file text e60156bd9ef6294e4cd6be991ceb64819cc4bf034b7cdb84f722910441decfeb
pay-4127 int 9400f1b21cb527d7fa3d3eabba93557a18ebe7a2ca4e471cfe5e4c5b4ca7f767
HASHES
rc=$?
[ $rc -eq 2 ] && unrunnable "the answer checker could not run."
[ $rc -eq 0 ] || fail "answers.txt is wrong or incomplete (see above)."
n=$(grep -c 'git ' "$DRILL_DIR/MY-NOTES.md" 2>/dev/null || true)
[ "${n:-0}" -ge 5 ] || fail "every answer is right, but MY-NOTES.md has ${n:-0} git command lines. Write down the command behind each answer (at least 5); that is what you will say in the interview."
pass "every answer matches."
