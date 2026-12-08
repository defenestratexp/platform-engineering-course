#!/usr/bin/env bash
# Launches the ledger as production runs it today. Replaces the container if it exists.
set -euo pipefail

docker rm -f course-m04-l04-ledger >/dev/null 2>&1 || true

# root:      the stats exporter needs the Docker socket
# the cap:   added during an old incident, "just in case"
docker run -d --name course-m04-l04-ledger \
    --network course-m04-l04-net \
    --user 0 \
    --cap-add @EXTRA_CAP@ \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -p 127.0.0.1:18441:8080 \
    course-m04-l04-ledger:1
