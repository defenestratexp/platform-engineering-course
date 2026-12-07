#!/usr/bin/env bash
# Objective pass/fail for e7-disk-full-du-disagrees. No self-grading.
#
# Asserts the SYMPTOM is gone without collateral damage:
#   - same container, never restarted (same id and start time)
#   - the event shipper that was running at setup is still running, same PID, and
#     still has its spool log open
#   - /data has at least 40 MB free, and a 20 MB upload can be written
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
C=e7-ingest
want=$(cat "$DRILL_DIR/.state/container" 2>/dev/null) || unrunnable "no drill state - run ./setup.sh."
got=$(docker inspect -f '{{.Id}} {{.State.StartedAt}}' $C 2>/dev/null) || unrunnable "container $C is gone - run ./setup.sh."
[ "$(docker inspect -f '{{.State.Running}}' $C)" = true ] || fail "the ingest service is down (container $C stopped). Killing a component takes the whole service with it."
[ "$want" = "$got" ] || fail "$C was restarted or recreated. The point is to free the space with zero downtime."

pid=$(cat "$DRILL_DIR/.state/shipper.pid")
docker exec $C sh -c "tr '\0' ' ' < /proc/$pid/cmdline" 2>/dev/null | grep -q shipper.py \
    || fail "the event shipper (PID $pid) is no longer running. Its events were going to the log pipeline."
docker exec $C sh -c "ls -l /proc/$pid/fd" 2>/dev/null | grep -q '/data/spool/' \
    || fail "the shipper no longer has a spool log open; it is running but shipping nothing."

avail=$(docker exec $C df -Pk /data | awk 'NR==2{print $4}')
info "/data available: $((avail / 1024)) MB"
[ "$avail" -ge $((40 * 1024)) ] || fail "/data still has only $((avail / 1024)) MB free."
docker exec $C sh -c 'head -c 20971520 /dev/zero > /data/incoming/.verify && rm -f /data/incoming/.verify' 2>/dev/null \
    || { docker exec $C rm -f /data/incoming/.verify; fail "a 20 MB upload still cannot be written to /data."; }
pass "/data has $((avail / 1024)) MB free, the service never restarted, and the shipper (PID $pid) is still running."
