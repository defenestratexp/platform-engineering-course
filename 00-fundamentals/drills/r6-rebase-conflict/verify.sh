#!/usr/bin/env bash
# Objective pass/fail for r6-rebase-conflict. No self-grading.
#
# Asserts:
#   - main is untouched (you rebase your branch, not the shared one)
#   - feature/jitter sits on top of main: main is its ancestor, no merge commits
#     between them, and still three commits (one per original change)
#   - no rebase half-done, clean tree
#   - at the branch tip, in a throwaway worktree: the repo's own tests pass, and both
#     behaviours hold - main's cap and your jitter - checked by importing the module
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
R="$DRILL_DIR/work/rate-limiter"
[ -d "$R/.git" ] && [ -f "$DRILL_DIR/work/.main-tip" ] || unrunnable "no drill repo - run ./setup.sh."
for d in rebase-merge rebase-apply; do [ -e "$R/.git/$d" ] && fail "the rebase is still in progress (git status says what's next)."; done
[ -e "$R/.git/MERGE_HEAD" ] && fail "a merge is in progress. This drill wants a rebase."
[ -z "$(git -C "$R" status --porcelain)" ] || fail "uncommitted changes in rate-limiter."
[ "$(git -C "$R" rev-parse main)" = "$(cat "$DRILL_DIR/work/.main-tip")" ] || fail "main moved. Rebase your branch onto main; don't change main."
git -C "$R" rev-parse -q --verify refs/heads/feature/jitter >/dev/null || fail "feature/jitter is gone."
git -C "$R" merge-base --is-ancestor main feature/jitter || fail "feature/jitter is not on top of main yet."
[ -z "$(git -C "$R" rev-list --merges main..feature/jitter)" ] || fail "there are merge commits between main and feature/jitter. Rebase, don't merge."
n=$(git -C "$R" rev-list --count main..feature/jitter)
[ "$n" -eq 3 ] || fail "feature/jitter has $n commits on top of main; it should still have its 3 (no squashing, nothing dropped)."

tmp=$(mktemp -d); trap 'git -C "$R" worktree remove --force "$tmp/wt" >/dev/null 2>&1; rm -rf "$tmp"' EXIT
git -C "$R" worktree add -q --detach "$tmp/wt" feature/jitter 2>/dev/null || unrunnable "could not make a worktree."
out=$(cd "$tmp/wt" && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -q 2>&1) || fail "the repo's tests fail at the tip of feature/jitter:
$out"
out=$(cd "$tmp/wt" && PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY' 2>&1
from limiter.backoff import backoff
assert abs(backoff(0) - 0.1) < 1e-9, "backoff(0) should still be 0.1"
assert abs(backoff(10) - 5.0) < 1e-9, "main's cap is gone: backoff(10) should be 5.0"
assert abs(backoff(10, max_delay=2.0) - 2.0) < 1e-9, "max_delay is not honoured"
assert abs(backoff(1, jitter=0.5, rng=lambda: 1.0) - 0.3) < 1e-9, "your jitter is gone"
assert abs(backoff(1, jitter=0.5, rng=lambda: 0.0) - 0.2) < 1e-9, "jitter with rng()=0 should add nothing"
import inspect, os
t = open(os.path.join("tests", "test_backoff.py")).read()
assert "test_cap" in t and "test_jitter" in t, "both branches' tests must survive the rebase"
PY
) || fail "at the tip of feature/jitter: $(printf '%s' "$out" | tail -n1)"
pass "feature/jitter is rebased onto main with both changes intact and the tests green."
