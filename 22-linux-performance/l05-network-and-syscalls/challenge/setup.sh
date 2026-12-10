#!/usr/bin/env bash
# l05 setup: starts container m22-l05 with the quotes service published on
# 127.0.0.1:18522, and two pricing backends inside it. The container can be traced from
# inside (it has CAP_SYS_PTRACE and the image has strace, ss, nstat and lsof). It stops
# itself after an hour; ./teardown.sh removes it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
IMAGE="nicolaka/netshoot:v0.13@sha256:a20c2531bf35436ed3766cd6cfe89d352b050ccc4d7005ce6400adf97503da1b"
NAME=m22-l05
W="$DRILL_DIR/work"

docker rm -f "$NAME" >/dev/null 2>&1 || true
mkdir -p "$W/conf"
cp "$DRILL_DIR/lab/quotes.ini" "$W/conf/quotes.ini"
echo "pulling the image if needed (nicolaka/netshoot:v0.13, pinned by digest)..."
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" --rm --label course=platform-engineering \
    --cpus 0.5 --memory 128m --pids-limit 100 --cap-add SYS_PTRACE \
    -p 127.0.0.1:18522:8080 \
    -v "$DRILL_DIR/lab:/lab:ro" -v "$W/conf:/etc/quotes" \
    "$IMAGE" timeout 3600 sh /lab/start.sh >/dev/null
wait_for 30 check_http "http://127.0.0.1:18522/quote?sku=1" 200 \
    || { echo "quotes did not come up; docker logs $NAME" >&2; exit 1; }
cat <<MSG

quotes is running in container $NAME, published on http://127.0.0.1:18522 .

  curl -s -w '  %{time_total}s\n' 'http://127.0.0.1:18522/quote?sku=4711'
  docker exec -it $NAME sh          # strace, ss, nstat, lsof, ps are in the box

The service's config is work/conf/quotes.ini (mounted at /etc/quotes in the box).
MSG
