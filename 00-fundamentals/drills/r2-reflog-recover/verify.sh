#!/usr/bin/env bash
# Objective pass/fail for r2-reflog-recover. No self-grading.
#
# Asserts on the REMOTE's main (work/origin.git), because "recovered" means pushed:
#   - what was already on origin is still there (no force-push over a teammate)
#   - the three lost auth commits and the runbook commit are all in main's history,
#     matched by patch-id, so cherry-pick, rebase or merge all pass
#   - the abandoned spike commit is not
# and that the clone is clean and not mid-operation. Only sha256 hashes of patch-ids
# live here.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
O="$DRILL_DIR/work/origin.git"; C="$DRILL_DIR/work/ledger-api"
[ -d "$O" ] && [ -d "$C/.git" ] && [ -f "$DRILL_DIR/work/.origin-tip" ] || unrunnable "no drill repos - run ./setup.sh."
OLD=$(cat "$DRILL_DIR/work/.origin-tip")

git -C "$O" merge-base --is-ancestor "$OLD" main 2>/dev/null \
    || fail "origin's main no longer contains what your teammate pushed ($(git -C "$O" log -1 --format='%h %s' "$OLD" 2>/dev/null)). Someone force-pushed."

have=$(git -C "$O" rev-list --no-merges main | while read -r c; do
    git -C "$O" show "$c" | git patch-id --stable | cut -d' ' -f1 | tr -d '\n' | sha256sum | cut -d' ' -f1
done)
need() {  # need <sha256> <what>
    printf '%s\n' "$have" | grep -qx "$1" || fail "origin's main is missing $2."
}
need 87770fb013158fc25a9800465248e80bac0a600aeef2e95ad42716143dbc427e "the first of your three auth commits"
need 0e7d8ec27414f6c8b78ff838cc83d700f8cbb0d0286528245023e45e234449b1 "the second of your three auth commits"
need 8ed34c539b23fa938104fdfe0e3446ef5db5312de5f2937f7ce04d2cf1659695 "the third of your three auth commits"
need 85b86a09bbdbffbc9b2e83581747fc89b88494ba5289e0055213a45173fefe05 "the runbook commit you made after the reset"
printf '%s\n' "$have" | grep -qx 6e75e68f00d196d1711585e34c7b6cb94ee5805660f0aee0b71812755073d723 \
    && fail "origin's main now has the abandoned cache spike in it. That one was thrown away on purpose."

for d in rebase-merge rebase-apply; do [ -e "$C/.git/$d" ] && fail "a rebase is still in progress in ledger-api."; done
for f in CHERRY_PICK_HEAD MERGE_HEAD REVERT_HEAD; do [ -e "$C/.git/$f" ] && fail "a ${f%_HEAD} is still in progress in ledger-api."; done
[ -z "$(git -C "$C" status --porcelain)" ] || fail "ledger-api has uncommitted changes."
[ "$(git -C "$C" rev-parse main)" = "$(git -C "$O" rev-parse main)" ] || fail "your local main and origin's main differ. Push, or pull."
pass "all three auth commits are back on main and pushed, nothing lost, nothing extra."
