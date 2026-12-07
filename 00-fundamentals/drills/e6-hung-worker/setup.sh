#!/usr/bin/env bash
# Builds the broken environment for e6-hung-worker. Idempotent: resets to the broken state.
# Two containers on a private Docker network; nothing on the drill host is changed.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker

W="$DRILL_DIR/work"
docker rm -f e6-worker e6-inventory >/dev/null 2>&1 || true
docker network rm e6-net >/dev/null 2>&1 || true
rm -rf "$W"; mkdir -p "$W"
cp "$DRILL_DIR/src/export.conf" "$W/export.conf"

docker network create e6-net >/dev/null
docker run -d --name e6-inventory --hostname inventory --network e6-net --network-alias inventory \
    --label course-drill=e6 -v "$DRILL_DIR/src/inventory.py:/app/inventory.py:ro" \
    python:3.12-slim python -u /app/inventory.py >/dev/null
wait_for 20 docker exec e6-inventory python -c 'import urllib.request; urllib.request.urlopen("http://localhost:8080/v1/items")' \
    || unrunnable "inventory did not come up."
docker run -d --name e6-worker --hostname export-worker --network e6-net --label course-drill=e6 \
    -v "$DRILL_DIR/src/worker.py:/app/worker.py:ro" -v "$W:/etc/export" \
    python:3.12-slim sh -c 'mkdir -p /var/lib/export && exec python -u /app/worker.py' >/dev/null
sleep 3

echo
echo "Environment up: containers e6-worker and e6-inventory on network e6-net."
echo "The worker's config is $W/export.conf (mounted at /etc/export/export.conf)."
echo "Worker log so far:"; docker logs e6-worker 2>&1 | sed 's/^/    /'
