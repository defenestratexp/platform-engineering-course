#!/usr/bin/env bash
# l03 setup: builds the two images (course-m04-l03-api:1, course-m04-l03-web:1) from images/,
# copies starter/ to work/ (run.sh and the exports/ directory) unless work/ exists, and runs
# work/run.sh once so you can see what happens.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker

for c in api web; do
    echo "building course-m04-l03-$c:1"
    docker build -q -t "course-m04-l03-$c:1" "$DRILL_DIR/images/$c" >/dev/null
done

if [ ! -d "$DRILL_DIR/work" ]; then
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "starter copied to work/."
else
    echo "work/ already exists; leaving it alone."
fi

echo "running work/run.sh:"
bash "$DRILL_DIR/work/run.sh" || true
sleep 3
echo
docker ps -a --filter "name=^course-m04-l03-" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
echo
echo "Ready. Read README.md. The app should answer on http://127.0.0.1:18431/healthz."
