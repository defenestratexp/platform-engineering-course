#!/usr/bin/env bash
# Builds the broken environment for e8-too-many-open-files. Idempotent: resets to the
# broken state. One container; its file-descriptor limit is set on the container only.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
C=e8-quotes; W="$DRILL_DIR/work"
docker rm -f $C >/dev/null 2>&1 || true
rm -rf "$W"; mkdir -p "$W"; cp "$DRILL_DIR/src/app.py" "$W/app.py"

docker run -d --name $C --hostname quotes-01 --label course-drill=e8 --ulimit nofile=128:128 \
    -p 127.0.0.1:18088:8080 -v "$W:/app" python:3.12-slim \
    sh -c 'mkdir -p /var/log/quotes && exec python -u /app/app.py' >/dev/null
wait_for 20 check_http "http://127.0.0.1:18088/quote?sym=UP" 200 || unrunnable "quotes did not come up."

# A morning's worth of traffic.
for i in $(seq 1 160); do curl -s -o /dev/null --max-time 2 "http://127.0.0.1:18088/quote?sym=S$((i % 40))" || true; done

echo
echo "Environment up: container $C, API on http://127.0.0.1:18088/quote?sym=ABC"
echo "The code is in $W/app.py (mounted at /app); restart with: docker restart $C"
