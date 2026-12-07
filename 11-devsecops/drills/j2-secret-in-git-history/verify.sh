#!/usr/bin/env bash
# Objective pass/fail for j2-secret-in-git-history. No self-grading.
#
# Asserts the SYMPTOM is gone: the key is not in ANY object in either repository's
# object database. Reachability is not the test - an unreachable object is still on
# disk and still served to anyone with the repo. When it is found, the failure says
# which state it is in:
#     reachable from a branch, tag or remote-tracking ref
#     reachable only from a backup ref (refs/original/ - what filter-branch leaves)
#     reachable only from a reflog
#     unreachable but not yet pruned
# Also asserts the repository was not destroyed to get there (history and release
# tags survive), and that ROTATION.md exists - rewriting history does not end the
# exposure; revoking the key does.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3

KEY_ID='AKIAZDRILL7J2EXAMPLE'
KEY_SECRET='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'
WS="$DRILL_DIR/workspace"
CLONE="$WS/payments-service"; ORIGIN="$WS/origin.git"
[ -d "$CLONE/.git" ] && [ -d "$ORIGIN" ] || unrunnable "workspace/ is missing - run ./setup.sh first."

# blobs_with_key <repo>: every blob in the object database that contains the key.
blobs_with_key() {
    git -C "$1" cat-file --batch-all-objects --batch-check='%(objectname) %(objecttype)' \
        | awk '$2=="blob"{print $1}' \
        | git -C "$1" cat-file --batch \
        | python3 -c '
import sys
keys = [k.encode() for k in sys.argv[1:]]
data = sys.stdin.buffer
while True:
    header = data.readline()
    if not header:
        break
    sha, _type, size = header.split()
    body = data.read(int(size)); data.read(1)
    if any(k in body for k in keys):
        print(sha.decode())
' "$KEY_ID" "$KEY_SECRET"
}

# classify <repo> <name>: fail with the state of the first offending blob found.
classify() {
    local repo=$1 name=$2 found
    found=$(blobs_with_key "$repo")
    [ -z "$found" ] && return 0
    local reach_refs reach_all reach_reflog
    reach_refs=$(git -C "$repo" rev-list --objects --branches --tags --remotes 2>/dev/null | cut -d' ' -f1)
    reach_all=$(git -C "$repo" rev-list --objects --all 2>/dev/null | cut -d' ' -f1)
    reach_reflog=$(git -C "$repo" rev-list --objects --all --reflog 2>/dev/null | cut -d' ' -f1)
    for b in $found; do
        if grep -qx "$b" <<<"$reach_refs"; then
            fail "$name: the key is still reachable from a branch, tag or remote-tracking ref (blob ${b:0:10})."
        elif grep -qx "$b" <<<"$reach_all"; then
            fail "$name: the key is only reachable from a backup ref now (see 'git for-each-ref'), but it is still there (blob ${b:0:10})."
        elif grep -qx "$b" <<<"$reach_reflog"; then
            fail "$name: the key is only reachable from a reflog now, but it is still there (blob ${b:0:10})."
        else
            fail "$name: no ref reaches the key any more, but the object is still on disk, unpruned (blob ${b:0:10})."
        fi
    done
}

# The repository has to survive the cleanup.
for r in "$CLONE" "$ORIGIN"; do
    n=$(git -C "$r" rev-list --count main 2>/dev/null || echo 0)
    [ "$n" -ge 7 ] || fail "$(basename "$r"): main has $n commits. The history has to survive the cleanup, not be squashed or replaced."
    for t in v1.2.0 v1.3.0; do
        git -C "$r" rev-parse -q --verify "refs/tags/$t" >/dev/null \
            || fail "$(basename "$r"): release tag $t is gone. Releases have to survive the cleanup."
    done
    git -C "$r" cat-file -e main:exporter/retry.py 2>/dev/null \
        || fail "$(basename "$r"): main no longer has the current code."
done

classify "$CLONE" "payments-service (the clone)"
classify "$ORIGIN" "origin.git (the remote)"

[ "$(git -C "$CLONE" rev-parse main)" = "$(git -C "$ORIGIN" rev-parse main)" ] \
    || fail "the clone's main and origin's main differ. The remote is what everyone else pulls from."

R="$DRILL_DIR/ROTATION.md"
[ -f "$R" ] || fail "history is clean, but there is no ROTATION.md. Removing the key from git does not stop anyone who already has it."
grep -qF "$KEY_ID" "$R" || fail "ROTATION.md does not name the key it is about ($KEY_ID)."
grep -qiE 'revok|deactivat|disabl|delet|rotat' "$R" || fail "ROTATION.md does not say what happens to the key itself."
[ "$(grep -c '[^[:space:]]' "$R")" -ge 4 ] || fail "ROTATION.md is too thin to act on."

pass "the key is gone from every object in both repositories, history survived, and the rotation is written down."
