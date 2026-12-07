#!/usr/bin/env bash
# Builds the broken environment for e7-disk-full-du-disagrees. Idempotent: resets to the
# broken state. One container with a 64 MB tmpfs at /data; nothing on the drill host's
# disks is touched.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
C=e7-ingest
docker rm -f $C >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/.state"; mkdir -p "$DRILL_DIR/.state"

docker run -d --name $C --hostname ingest-01 --label course-drill=e7 --tmpfs /data:size=64m \
    -v "$DRILL_DIR/src:/app:ro" python:3.12-slim bash /app/run.sh >/dev/null
spooled() { [ "$(docker exec $C stat -c %s /data/spool/events.log 2>/dev/null || echo 0)" -gt 60000000 ]; }
wait_for 60 spooled || unrunnable "the shipper never wrote its backlog."

# Last night's logrotate run (the stanza has no copytruncate and no postrotate).
docker exec $C sh -c 'cd /data/spool && mv events.log events.log.1 && gzip -9 events.log.1'
sleep 6

docker inspect -f '{{.Id}} {{.State.StartedAt}}' $C > "$DRILL_DIR/.state/container"
docker exec $C cat /run/shipper.pid > "$DRILL_DIR/.state/shipper.pid"

echo
echo "Environment up: container $C (the box is 'ingest-01'), data volume at /data."
docker logs $C 2>&1 | tail -n 3 | sed 's/^/    /'
