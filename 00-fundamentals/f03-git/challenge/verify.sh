#!/usr/bin/env bash
# Grades f03 by the state of the shared remote (work/origin.git) and your clone:
#   - nothing already published was rewritten (origin's main still contains it)
#   - work/first-bad.txt names the commit that introduced the regression
#     (verify finds that commit itself by testing the published history)
#   - origin's main behaves correctly: the regression is gone, --si works and is in the
#     usage text, -h still works, the existing tests pass
#   - your clone is clean, not mid-operation, and in step with origin
# It checks behaviour, not how you got there: revert, a forward fix, cherry-pick, merge or
# rebase of your local work all pass.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd tar

W="$DRILL_DIR/work"; O="$W/origin.git"; C="$W/humanize"
[ -d "$O" ] && [ -d "$C/.git" ] && [ -f "$W/.published" ] || unrunnable "no lab repos. Run ./setup.sh."
OLD=$(cat "$W/.published")
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# extract <rev> <dir>: a clean copy of a commit's tree, without touching any repo state
extract() { rm -rf "$2"; mkdir -p "$2"; git -C "$O" archive "$1" | tar -x -C "$2"; }

info "published history intact"
git -C "$O" merge-base --is-ancestor "$OLD" main 2>/dev/null \
    || fail "origin's main no longer contains the history that was already published (it was at $(git -C "$O" rev-parse --short "$OLD")). Shared history was rewritten, which breaks every teammate's clone."

info "first bad commit"
bad=""
for c in $(git -C "$O" rev-list --reverse "$OLD"); do
    extract "$c" "$T/probe"
    if [ "$(bash "$T/probe/bin/humanize" 1048576 2>/dev/null)" != "1.0M" ]; then bad=$c; break; fi
done
[ -n "$bad" ] || unrunnable "could not find the regression in the published history; the lab repo looks damaged. Run ./teardown.sh and ./setup.sh."
[ -f "$W/first-bad.txt" ] || fail "work/first-bad.txt doesn't exist. Put the hash of the commit that introduced the regression in it."
ans=$(tr -d '[:space:]' < "$W/first-bad.txt")
[ -n "$ans" ] || fail "work/first-bad.txt is empty."
got=$(git -C "$O" rev-parse --verify --quiet "${ans}^{commit}" 2>/dev/null) || fail "work/first-bad.txt contains '$ans', which isn't a commit in the shared repo."
[ "$got" = "$bad" ] || fail "work/first-bad.txt names $(git -C "$O" log -1 --format='%h "%s"' "$got"), which is not the first bad commit."

info "behaviour of origin's main"
extract main "$T/tip"
h="$T/tip/bin/humanize"
[ -f "$h" ] || fail "bin/humanize is missing from origin's main."
expect() {  # expect <want> args...
    local want=$1; shift
    local got; got=$(bash "$h" "$@" 2>&1); local rc=$?
    [ $rc -eq 0 ] && [ "$got" = "$want" ] || fail "on origin's main, 'humanize $*' printed '$got' (exit $rc); expected '$want'."
}
expect 0B 0
expect 512B 512
expect 1023B 1023
expect 1.0K 1024
expect 1.5K 1536
expect 1.0M 1048576
expect 1023.9K 1048575
expect 3.0G 3221225472
expect 2.0T 2199023255552
expect 999B --si 999
expect 1.0kB --si 1000
expect 1.5kB --si 1500
expect 1.0MB --si 1000000
expect 2.5GB --si 2500000000
for flag in -h --help; do
    out=$(bash "$h" "$flag" 2>&1) || fail "on origin's main, 'humanize $flag' exits non-zero."
    case $out in *--si*) ;; *) fail "on origin's main, 'humanize $flag' doesn't mention --si: '$out'";; esac
done
[ -x "$T/tip/tests/basic.sh" ] || fail "tests/basic.sh is missing or not executable on origin's main."
"$T/tip/tests/basic.sh" >"$T/tests.out" 2>&1 || fail "tests/basic.sh fails on origin's main: $(head -n 3 "$T/tests.out")"

info "your clone"
for d in rebase-merge rebase-apply; do [ -e "$C/.git/$d" ] && fail "a rebase is still in progress in work/humanize."; done
for f in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    [ -e "$C/.git/$f" ] && fail "work/humanize is still in the middle of a ${f%_*} (finish or reset it)."
done
[ -z "$(git -C "$C" status --porcelain)" ] || fail "work/humanize has uncommitted or untracked changes."
[ "$(git -C "$C" rev-parse main 2>/dev/null)" = "$(git -C "$O" rev-parse main)" ] \
    || fail "your local main and origin's main differ. Push (or pull)."

pass "regression found and fixed without rewriting history, --si recovered, everything pushed."
