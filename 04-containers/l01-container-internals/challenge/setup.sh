#!/usr/bin/env bash
# l01 setup: builds the three services from starter/ exactly as they shipped and starts
# them as course-m04-l01-gateway, -batch and -spooler. Copies starter/ to work/ (your copy:
# the Dockerfiles you fix and answers.txt) unless work/ already exists.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker

P=course-m04-l01
for c in gateway batch spooler; do docker rm -f "$P-$c" >/dev/null 2>&1 || true; done

for c in gateway batch spooler; do
    echo "building $P-$c:incident"
    docker build -q -t "$P-$c:incident" "$DRILL_DIR/starter/$c" >/dev/null
done

# A different memory limit each time, so the answer has to be looked up.
limits=(40 48 56 64)
mem=${limits[$((RANDOM % 4))]}m

docker run -d --name "$P-gateway" -p 127.0.0.1:18411:8080 "$P-gateway:incident" >/dev/null
docker run -d --name "$P-spooler" "$P-spooler:incident" >/dev/null
docker run -d --name "$P-batch" --memory "$mem" --memory-swap "$mem" "$P-batch:incident" >/dev/null

if [ ! -d "$DRILL_DIR/work" ]; then
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "starter copied to work/."
else
    echo "work/ already exists; leaving it alone."
fi

echo "waiting for the batch job to finish its run..."
wait_for 60 sh -c "[ \"\$(docker inspect -f '{{.State.Status}}' $P-batch)\" = exited ]" || true
echo
docker ps -a --filter "name=^$P-" --format 'table {{.Names}}\t{{.Status}}'
echo
echo "Ready. Read README.md. Leave these three containers alone until verify.sh passes."
