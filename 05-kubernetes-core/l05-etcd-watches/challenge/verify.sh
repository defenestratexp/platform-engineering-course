#!/usr/bin/env bash
# l05 verify: work/bump.sh never loses an increment under concurrent writers, and
# work/watch.sh resumes from a resourceVersion and reports 410 Gone with exit code 3.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
require_cmd timeout
NS=m05-l05
CM=counter
WORKERS=${WORKERS:-8}
BUMPS=${BUMPS:-5}

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
kc -n "$NS" get configmap "$CM" >/dev/null 2>&1 \
    || fail "ConfigMap $CM is missing from $NS. Run ./teardown.sh && ./setup.sh."

BUMP="$DRILL_DIR/work/bump.sh"
WATCH="$DRILL_DIR/work/watch.sh"
[ -x "$BUMP" ] || fail "work/bump.sh is missing or not executable."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

count() { kc -n "$NS" get configmap "$CM" -o jsonpath='{.data.count}'; }
rv() { kc -n "$NS" get configmap "$CM" -o jsonpath='{.metadata.resourceVersion}'; }
set_count() {
    kc -n "$NS" patch configmap "$CM" --type merge -p "{\"data\":{\"count\":\"$1\"}}" >/dev/null \
        || unrunnable "could not reset the counter."
}

# ------------------------------------------------------------------ part 1 ---
info "part 1: $WORKERS concurrent writers x $BUMPS bumps each"
set_count 0
worker() {
    local id=$1 i
    for i in $(seq "$BUMPS"); do
        if ! timeout 90 "$BUMP" "$NS" "$CM" >>"$TMP/worker-$id.log" 2>&1; then
            echo "bump $i failed" >>"$TMP/worker-$id.fail"
        fi
    done
}
for w in $(seq "$WORKERS"); do worker "$w" & done
wait

failed=$(cat "$TMP"/worker-*.fail 2>/dev/null | wc -l)
[ "$failed" -eq 0 ] || fail "$failed bump.sh call(s) exited non-zero or took over 90 s. A conflict is something to handle, not to report. Last output: $(tail -3 "$TMP"/worker-*.log 2>/dev/null | tail -3)"
want=$(( WORKERS * BUMPS ))
got=$(count)
[ "$got" = "$want" ] || fail "after $want successful bump.sh calls the count is ${got:-empty}, not $want. Updates were lost (or doubled)."
info "count is exactly $want"

# ------------------------------------------------------------------ part 2 ---
info "part 2: resume a watch from a resourceVersion"
[ -x "$WATCH" ] || fail "part 1 passed, but work/watch.sh is missing or not executable."
base=$(( RANDOM % 900 + 100 ))
set_count "$base"
from=$(rv)
: >"$TMP/want"
for k in 1 2 3 4; do
    v=$(( base + k * 7 ))
    newrv=$(kc -n "$NS" patch configmap "$CM" --type merge -p "{\"data\":{\"count\":\"$v\"}}" \
        -o jsonpath='{.metadata.resourceVersion}') || unrunnable "could not update the counter."
    echo "$newrv $v" >>"$TMP/want"
done
# Changes made after the watch is asked for must not be printed (n is 4).
timeout 30 "$WATCH" "$NS" "$CM" "$from" 4 >"$TMP/got" 2>"$TMP/watch.err"
rc=$?
[ $rc -ne 124 ] || fail "watch.sh did not exit within 30 s after the 4 changes already existed. It must stop after n changes."
[ $rc -eq 0 ] || fail "watch.sh exited $rc for a valid resourceVersion. stderr: $(head -3 "$TMP/watch.err")"
# Ignore blank lines and surrounding spaces; nothing else.
sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$TMP/got" >"$TMP/got.clean"
if ! diff -q "$TMP/want" "$TMP/got.clean" >/dev/null; then
    fail "watch.sh from resourceVersion $from printed:
$(head -8 "$TMP/got.clean")
but the 4 changes after that version were:
$(cat "$TMP/want")"
fi
info "watch.sh replayed exactly the 4 changes after $from"

# A second resume point, from the middle of the history.
mid=$(sed -n '2p' "$TMP/want" | cut -d' ' -f1)
timeout 30 "$WATCH" "$NS" "$CM" "$mid" 2 >"$TMP/got2" 2>/dev/null \
    || fail "watch.sh failed when resuming from resourceVersion $mid."
sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$TMP/got2" >"$TMP/got2.clean"
sed -n '3,4p' "$TMP/want" | diff -q - "$TMP/got2.clean" >/dev/null \
    || fail "watch.sh from resourceVersion $mid should print changes 3 and 4 only; it printed: $(tr '\n' '|' <"$TMP/got2.clean")"

# ------------------------------------------------------------------ part 3 ---
info "part 3: a resourceVersion that is too old"
timeout 30 "$WATCH" "$NS" "$CM" 1 1 >"$TMP/got3" 2>"$TMP/err3"
rc=$?
[ $rc -ne 124 ] || fail "watch.sh hung on a resourceVersion that is too old (it should get 410 Gone at once)."
[ $rc -eq 3 ] || fail "watch.sh exited $rc for resourceVersion 1, which the server no longer has. The contract says exit 3."
[ ! -s "$TMP/got3" ] || fail "watch.sh printed change lines for a resourceVersion it could not watch from: $(head -2 "$TMP/got3")"

pass "no lost updates across $want concurrent bumps; watch resumes exactly and reports 410 as exit 3"
