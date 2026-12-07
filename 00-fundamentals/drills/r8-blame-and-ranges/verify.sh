#!/usr/bin/env bash
# Objective pass/fail for r8-blame-and-ranges. No self-grading.
#
# Checks answers.txt against sha256 hashes of the normalised answers (never the answers
# themselves), and that MY-NOTES.md records the git commands that produced them.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
REPO="$DRILL_DIR/work/billing"
[ -d "$REPO/.git" ] || unrunnable "no drill repo - run ./setup.sh."
python3 "$DRILL_DIR/../../../lib/gitrepo.py" check-answers "$DRILL_DIR/answers.txt" "$REPO" <<'HASHES'
fee-commit commit 3f7b077d20d74630d74c8b628546acb3fd599c0da9f8a693154e1f1a473a1eb7
ticket text 844afed61229c65cda4b133074ad4d0e742db70b92a9f556fb47477e77fe7ef3
release-only int 4b227777d4dd1fc61c6f884f48641d02b4d121d3fd328cb08b5531fcacdabf8a
main-since-cut int 39fa9ec190eee7b6f4dff1100d6343e10918d044c75eac8f9e9a2596173f80c9
still-to-port int d4735e3a265e16eee03f59718b9b5d03019c07d8b6c51f90da3a666eec13ab35
HASHES
rc=$?
[ $rc -eq 2 ] && unrunnable "the answer checker could not run."
[ $rc -eq 0 ] || fail "answers.txt is wrong or incomplete (see above)."
n=$(grep -c 'git ' "$DRILL_DIR/MY-NOTES.md" 2>/dev/null || true)
[ "${n:-0}" -ge 4 ] || fail "every answer is right, but MY-NOTES.md has ${n:-0} git command lines. Write down the command behind each answer (at least 4); that is what you will say in the interview."
pass "every answer matches."
