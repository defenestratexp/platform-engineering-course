#!/usr/bin/env bash
# Objective pass/fail for e8-too-many-open-files. No self-grading.
#
# Asserts the SYMPTOM is gone and stays gone:
#   - 500 requests in a row all return 200 with a quote
#   - the server's open file descriptors do not grow with traffic (a bigger limit only
#     postpones the outage; the leak has to be fixed)
#   - every request still lands in the audit log, exactly once (compliance requirement)
#   - MY-NOTES.md shows the error and how the leak was found; if you raised the limit
#     too, it says why
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
C=e8-quotes; URL=http://127.0.0.1:18088/quote
[ "$(docker inspect -f '{{.State.Running}}' $C 2>/dev/null)" = true ] || unrunnable "$C is not running - run ./setup.sh (or docker start $C)."
wait_for 15 check_http "$URL?sym=UP" 200 || fail "the API is not answering on $URL."

fds() { docker exec $C sh -c 'ls /proc/1/fd | wc -l'; }
f0=$(fds); run="v$RANDOM$RANDOM"; bad=0
for i in $(seq 1 500); do
    out=$(curl -s --max-time 3 "$URL?sym=V$((i % 50))&rid=$run-$i") || { bad=$((bad + 1)); continue; }
    case "$out" in *'"price"'*) ;; *) bad=$((bad + 1)) ;; esac
done
f1=$(fds)
info "500 requests: $bad failed; open fds $f0 -> $f1"
[ $bad -eq 0 ] || fail "$bad of 500 requests failed."
[ $((f1 - f0)) -le 10 ] || fail "the server's open fds grew from $f0 to $f1 over 500 requests. It is still leaking; a bigger limit only moves the outage."

lines=$(docker exec $C sh -c "cat /var/log/quotes/audit-*.log" 2>/dev/null | grep -c "rid=$run-")
[ "$lines" -eq 500 ] || fail "the audit log has $lines lines for these 500 requests; compliance needs exactly one each."

N="$DRILL_DIR/MY-NOTES.md"
grep -Eqi 'EMFILE|too many open files' "$N" || fail "MY-NOTES.md does not record the error the service hit."
grep -Eqi 'lsof|/proc/[^[:space:]]*/fd' "$N" || fail "MY-NOTES.md does not show how you counted or identified the open fds (lsof or /proc/<pid>/fd)."
soft=$(docker exec $C sh -c 'grep "Max open files" /proc/1/limits' | awk '{print $4}')
if [ "${soft:-128}" != 128 ]; then
    grep -Eqi 'nofile|ulimit|RLIMIT_NOFILE|open files limit' "$N" \
        || fail "the fd limit was raised to $soft but MY-NOTES.md does not say why."
fi
pass "500/500 requests served, fds steady at $f1, one audit line per request."
