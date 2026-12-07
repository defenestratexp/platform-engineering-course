#!/usr/bin/env bash
# Objective pass/fail for r1-bisect-run. No self-grading.
#
# 1. answers.txt names the first bad commit (checked against a sha256, never the answer).
# 2. bisect-test.sh, run the way `git bisect run` runs it, gives an answer bisect can use
#    at a commit that does not build: exit 125, not "bad".
# 3. A fresh `git bisect run bisect-test.sh` between v1.8 and the original tip, in a
#    throwaway clone, lands on the same commit. Your script has to find it, not you.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
REPO="$DRILL_DIR/work/shopcart"
[ -d "$REPO/.git" ] && [ -f "$DRILL_DIR/work/.tip" ] || unrunnable "no drill repo - run ./setup.sh."
TIP=$(cat "$DRILL_DIR/work/.tip")

python3 "$DRILL_DIR/../../../lib/gitrepo.py" check-answers "$DRILL_DIR/answers.txt" "$REPO" <<'HASHES' || fail "answers.txt is wrong or incomplete."
first-bad commit 2fdc5482c225eb3193218cf17c9878a4cf93dc59de49f025f7ec56ab9c95ce05
HASHES

T="$DRILL_DIR/bisect-test.sh"
[ -f "$T" ] || fail "no bisect-test.sh. The answer has to come from an automated bisect run."
[ -x "$T" ] || fail "bisect-test.sh is not executable (git bisect run needs to exec it)."
grep -q 'DRILL-STUB' "$T" && fail "bisect-test.sh is still the stub."

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
git clone -q "$REPO" "$tmp/c" 2>/dev/null || unrunnable "could not clone $REPO."
cd "$tmp/c" || unrunnable "clone missing"
git -c advice.detachedHead=false checkout -q "$TIP~90" || unrunnable "commit $TIP~90 missing - run ./setup.sh."
( timeout 60 "$T" ) >/dev/null 2>&1; rc=$?
info "bisect-test.sh at a commit that does not build: exit $rc"
[ $rc -eq 125 ] || fail "at $(git log -1 --format='%h %s') the package does not build, and your script exited $rc. Bisect reads that as $( [ $rc -eq 0 ] && echo good || echo bad ). What exit code tells bisect 'can't test this one'?"

git checkout -q "$TIP"
git bisect start "$TIP" v1.8 >/dev/null 2>&1 || unrunnable "git bisect start failed in the clone."
out=$(timeout 300 git bisect run "$T" 2>&1); rc=$?
found=$(printf '%s\n' "$out" | sed -n 's/^\([0-9a-f]\{40\}\) is the first bad commit$/\1/p' | head -n1)
git bisect reset -q >/dev/null 2>&1 || true
[ -n "$found" ] || fail "git bisect run with your script did not finish on a single commit (exit $rc). Last lines:
$(printf '%s\n' "$out" | tail -n 6)"
info "bisect run with your script: $(git log -1 --format='%h %s' "$found")"
want=$(sed -n 's/^first-bad:[[:space:]]*//p' "$DRILL_DIR/answers.txt" | head -n1)
want=$(git rev-parse --verify -q "$want^{commit}")
[ "$found" = "$want" ] || fail "your bisect-test.sh leads bisect to $found, not the commit in answers.txt."
pass "bisect run finds the regression on its own: $(git log -1 --format='%h %s' "$found")"
