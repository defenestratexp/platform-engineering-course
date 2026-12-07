#!/usr/bin/env bash
# Objective pass/fail for e6-hung-worker. No self-grading.
#
# Asserts the SYMPTOM is gone: the long-running worker (the container's main process,
# not a one-off run) has logged a complete export of all 250 items, a fresh export run
# finishes inside 20 seconds, and the export file holds every item. Adding a timeout
# alone does not pass: the export has to complete, not fail faster.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
for c in e6-worker e6-inventory; do
    [ "$(docker inspect -f '{{.State.Running}}' $c 2>/dev/null)" = true ] || unrunnable "$c is not running - run ./setup.sh (or docker start $c)."
done

docker logs e6-worker 2>&1 | grep -q 'export complete: 250 items' \
    || fail "the running worker has never completed an export. Last log line: $(docker logs e6-worker 2>&1 | tail -n1)"

out=$(timeout 25 docker exec e6-worker timeout 20 python -u /app/worker.py --once 2>&1); rc=$?
[ $rc -eq 0 ] || fail "a fresh export run did not finish in 20s (exit $rc): $(printf '%s' "$out" | tail -n1)"
printf '%s' "$out" | grep -q 'export complete: 250 items' || fail "a fresh run did not export all 250 items: $out"
n=$(docker exec e6-worker python -c 'import json; print(len(json.load(open("/var/lib/export/items.json"))))' 2>/dev/null)
[ "${n:-0}" -eq 250 ] || fail "the export file holds ${n:-0} items, not 250."
pass "the worker completes the export (250 items) and a fresh run finishes in seconds."
