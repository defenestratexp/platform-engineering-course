#!/usr/bin/env bash
# l01 setup: starts container m22-l01 ("box-7"): an api process and five background
# workers in a slot capped at 1 CPU, 256 MB of memory and 80 processes. One worker is
# misbehaving, picked at random each time you run this, so running it again gives you a
# new incident. The container stops itself after an hour; ./teardown.sh removes it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd python3
IMAGE="python:3.12-alpine@sha256:f78d4aeebc7903c6a445e7480e2d765dc0f67e6d235564e66f1f556172e60612"
NAME=m22-l01

docker rm -f "$NAME" >/dev/null 2>&1 || true
mkdir -p "$DRILL_DIR/work/box"
cp "$DRILL_DIR/box/box.py" "$DRILL_DIR/work/box/box.py"
python3 - "$DRILL_DIR/work/box/scenario.dat" <<'PY'
import base64, json, random, sys, zlib
roles = ["indexer", "thumbnailer", "reportgen", "cachewarm", "mailer"]
random.shuffle(roles)
sc = {"fault": random.choice(["cpu", "pids"]), "culprit": roles[0], "memhog": roles[1], "bursty": roles[2]}
open(sys.argv[1], "w").write(base64.b64encode(zlib.compress(json.dumps(sc).encode())).decode())
PY
if [ ! -f "$DRILL_DIR/work/answer.json" ]; then
    cp "$DRILL_DIR/starter/answer.json" "$DRILL_DIR/work/answer.json"
fi

echo "pulling the image if needed (python:3.12-alpine, pinned by digest)..."
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" --label course=platform-engineering \
    --rm --cpus 1 --memory 256m --memory-swap 256m --pids-limit 80 \
    -v "$DRILL_DIR/work/box:/lab:ro" \
    "$IMAGE" timeout 3600 python3 /lab/box.py >/dev/null
sleep 8
cat <<MSG

box-7 is running as container $NAME (1 CPU, 256 MB, 80 processes; it stops itself in an hour).

  docker logs --tail 20 $NAME        # what the api is saying
  docker top $NAME                   # its processes, as host PIDs

Investigate from the host with the tools in the lesson. Answer in work/answer.json, then
./verify.sh. Running ./setup.sh again starts a fresh incident (maybe a different one).
MSG
