#!/usr/bin/env bash
# l04 verify: on the running ingest-2 box, without a restart of the box or of ingest,
# ingest accepts records for 30 s with no errors; /spool stays below 70% of its inodes
# with at least the last 200 shipped records kept; /var/log/app is below 50% full; and
# ingest writes to a log file that exists (no deleted-but-open file).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd python3
NAME=m22-l04
WINDOW=${L04_WINDOW:-30}
ST="$DRILL_DIR/work/.state"

[ -f "$ST" ] || fail "no incident state. Run ./setup.sh first."
started0=$(sed -n 1p "$ST"); pid0=$(sed -n 2p "$ST")
[ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = true ] \
    || fail "container $NAME is not running. The box must not be restarted: ./teardown.sh && ./setup.sh to start over."
[ "$(docker inspect -f '{{.State.StartedAt}}' "$NAME")" = "$started0" ] \
    || fail "container $NAME was restarted. The fix has to be done live."
docker exec "$NAME" test -d "/proc/$pid0" && [ "$(docker exec "$NAME" cat "/proc/$pid0/comm" 2>/dev/null)" = ingest ] \
    || fail "ingest (pid $pid0 in the box) is gone. It must not be killed or restarted."

status() { docker exec "$NAME" cat /run/ingest/status; }
field() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"; }
s0=$(status) || fail "cannot read /run/ingest/status."
info "watching ingest for ${WINDOW}s..."
max_inode=0
for _ in $(seq 1 "$WINDOW"); do
    sleep 1
    u=$(docker exec "$NAME" df -i /spool | awk 'NR==2 {gsub("%","",$5); print $5}')
    [ "${u:-100}" -gt "$max_inode" ] && max_inode=$u
done
s1=$(status) || fail "cannot read /run/ingest/status."
acc=$(( $(field "$s1" accepted) - $(field "$s0" accepted) ))
err=$(( $(field "$s1" errors) - $(field "$s0" errors) ))
sent=$(docker exec "$NAME" sh -c 'ls /spool/sent | wc -l')
logpct=$(docker exec "$NAME" df /var/log/app | awk 'NR==2 {gsub("%","",$5); print $5}')
deleted=$(docker exec "$NAME" sh -c "ls -l /proc/$pid0/fd 2>/dev/null | grep -c '(deleted)'")
info "accepted +$acc, errors +$err, /spool inodes peaked at ${max_inode}%, $sent shipped records kept, /var/log/app ${logpct}% full"

[ "$err" -eq 0 ] || fail "ingest logged $err error(s) in ${WINDOW}s (last: $(field "$s1" last_error))."
[ "$acc" -ge $(( WINDOW * 60 )) ] || fail "ingest accepted only $acc records in ${WINDOW}s; it should manage about 100 a second."
[ "$max_inode" -lt 70 ] || fail "/spool reached ${max_inode}% of its inodes during the window. It will run out again."
[ "$sent" -ge 200 ] || fail "only $sent shipped records are kept in /spool/sent; replay needs at least the last 200."
[ "$deleted" -eq 0 ] || fail "ingest still holds a deleted file open. Its log will fill /var/log/app again."
docker exec "$NAME" test -f /var/log/app/ingest.log || fail "/var/log/app/ingest.log does not exist."
[ "${logpct:-100}" -lt 50 ] || fail "/var/log/app is ${logpct}% full."
pass "ingest is accepting cleanly, the spool's inodes are under control, and its log is a real file with room."
