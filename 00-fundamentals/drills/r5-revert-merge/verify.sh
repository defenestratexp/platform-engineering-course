#!/usr/bin/env bash
# Objective pass/fail for r5-revert-merge. No self-grading.
#
# Asserts on origin's main, because the fix has to ship:
#   - everything that was on origin's main is still in its history (no rewrite)
#   - the code (notifier/, tests/, templates/) is exactly what it would be had the
#     batch-send feature never merged, with the two later fixes kept. Compared as a
#     sha256 of `git ls-tree`, so any route to that tree passes. CHANGELOG.md is yours
#     to edit or not.
# and that the clone is clean and in step with origin.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
O="$DRILL_DIR/work/origin.git"; C="$DRILL_DIR/work/notifier"
[ -d "$O" ] && [ -d "$C/.git" ] && [ -f "$DRILL_DIR/work/.origin-tip" ] || unrunnable "no drill repos - run ./setup.sh."
OLD=$(cat "$DRILL_DIR/work/.origin-tip")
[ "$(git -C "$O" config receive.denyNonFastForwards)" = true ] || fail "origin's branch protection was switched off. Put it back (./setup.sh starts over)."
git -C "$O" merge-base --is-ancestor "$OLD" main 2>/dev/null || fail "origin's main lost history it already had."
[ "$(git -C "$O" rev-parse main)" != "$OLD" ] || fail "origin's main hasn't changed. The feature is still live."
got=$(git -C "$O" ls-tree -r main -- notifier tests templates | sha256sum | cut -d' ' -f1)
if [ "$got" != dbb510a74ca716bf2d85817a1c688905be109e7c1a2c2351aa420850535061ba ]; then
    git -C "$O" cat-file -e main:notifier/batch.py 2>/dev/null && fail "origin's main still ships notifier/batch.py."
    grep -q Welcom\  <(git -C "$O" show main:templates/welcome.txt 2>/dev/null) && fail "the welcome-email typo fix was lost along the way."
    fail "origin's main code is not 'everything except the batch-send feature'. Compare notifier/, tests/ and templates/ with what main had before the merge, plus the later fixes."
fi
for d in rebase-merge rebase-apply; do [ -e "$C/.git/$d" ] && fail "a rebase is still in progress in notifier."; done
for f in CHERRY_PICK_HEAD MERGE_HEAD REVERT_HEAD; do [ -e "$C/.git/$f" ] && fail "a ${f%_HEAD} is still in progress in notifier."; done
[ -z "$(git -C "$C" status --porcelain)" ] || fail "notifier has uncommitted changes."
[ "$(git -C "$C" rev-parse main)" = "$(git -C "$O" rev-parse main)" ] || fail "local main and origin's main differ."
pass "batch-send is backed out of main, history intact, later fixes kept."
