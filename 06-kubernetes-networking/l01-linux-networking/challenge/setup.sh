#!/usr/bin/env bash
# l01 setup: builds a one-node "cluster" entirely inside Docker.
#   m06-l01-node      privileged container = the node; pods are network namespaces in it
#   m06-l01-internet  plain container on the same Docker network = "the internet"
# Nothing is changed on your machine's own network stack: every bridge, veth, route and
# iptables rule lives in the node container's network namespace.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker

IMG=nicolaka/netshoot:v0.14
NET=m06-l01 NODE=m06-l01-node INET=m06-l01-internet

if docker container inspect "$NODE" >/dev/null 2>&1 || docker container inspect "$INET" >/dev/null 2>&1; then
    echo "the lab containers already exist; run ./teardown.sh first for a clean start." >&2
    exit 1
fi

echo "pulling $IMG (once) ..."
docker pull -q "$IMG" >/dev/null
docker network inspect "$NET" >/dev/null 2>&1 || docker network create --label course=platform-engineering "$NET" >/dev/null

docker run -d --name "$INET" --hostname internet --network "$NET" \
    --label course=platform-engineering "$IMG" \
    sh -c 'mkdir -p /www && head -c 2097152 /dev/urandom > /www/blob \
           && echo "hello from the internet" > /www/index.html \
           && cd /www && exec python3 -m http.server 80' >/dev/null

docker run -d --name "$NODE" --hostname node --privileged --network "$NET" \
    --label course=platform-engineering "$IMG" sleep infinity >/dev/null

docker exec -i "$NODE" bash -s < "$DRILL_DIR/node/bootstrap.sh"

INET_IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$INET")
echo
echo "Lab is up. The node:      docker exec -it $NODE bash"
echo "            The internet: http://$INET_IP/ (container $INET)"
echo "Read README.md for the ticket."
