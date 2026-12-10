#!/usr/bin/env bash
# l04 setup: starts container m22-l04, the "ingest-2" box: an ingest process and a shipper
# writing to two small tmpfs filesystems (/spool and /var/log/app), so nothing here touches
# a real disk. It then replays last night: a week of shipped records left in /spool/sent,
# and a log rotation that deleted ingest's log without telling it. The container stops
# itself after an hour; ./teardown.sh removes it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
IMAGE="nicolaka/netshoot:v0.13@sha256:a20c2531bf35436ed3766cd6cfe89d352b050ccc4d7005ce6400adf97503da1b"
NAME=m22-l04
W="$DRILL_DIR/work"

docker rm -f "$NAME" >/dev/null 2>&1 || true
mkdir -p "$W/conf"
cp "$DRILL_DIR/lab/shipper.conf" "$W/conf/shipper.conf"
echo "pulling the image if needed (nicolaka/netshoot:v0.13, pinned by digest)..."
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" --rm --label course=platform-engineering \
    --cpus 0.5 --memory 128m --pids-limit 50 \
    --tmpfs /spool:size=32m,nr_inodes=3000 \
    --tmpfs /var/log/app:size=8m \
    --tmpfs /run/ingest:size=1m \
    -v "$DRILL_DIR/lab:/lab:ro" -v "$W/conf:/etc/shipper" \
    "$IMAGE" timeout 3600 sh /lab/start.sh >/dev/null
wait_for 30 docker exec "$NAME" test -s /run/ingest/status || { echo "ingest did not start" >&2; exit 1; }
docker exec "$NAME" pgrep -x shipper >/dev/null || { echo "shipper did not start" >&2; exit 1; }

# a week of shipped records, kept "for replay"
docker exec "$NAME" python3 -c '
import json, os
os.makedirs("/spool/sent", exist_ok=True)
for i in range(2850):
    with open(f"/spool/sent/rec-0{i:08d}.json", "w") as f:
        f.write(json.dumps({"seq": i, "old": True}))
'
# 03:00 log rotation: the old log is removed; nobody tells ingest
docker exec "$NAME" rm -f /var/log/app/ingest.log

{
    docker inspect -f '{{.State.StartedAt}}' "$NAME"
    docker exec "$NAME" cat /run/ingest/pid
} > "$W/.state"
sleep 5
cat <<MSG

ingest-2 is running as container $NAME (it stops itself in an hour).

  docker exec $NAME cat /run/ingest/status     # accepted / errors / last error
  docker exec -it $NAME sh                     # a shell on the box (df, ls, lsof, python3)

The shipper's config is work/conf/shipper.conf (mounted at /etc/shipper in the box).
MSG
