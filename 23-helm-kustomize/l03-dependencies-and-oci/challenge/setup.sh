#!/usr/bin/env bash
# l03 setup: starts the team's chart registry, a local OCI registry (the open-source
# "distribution" registry) in a Docker container bound to 127.0.0.1 on a free port.
# Its address is written to .state/registry. No cluster is needed for this challenge.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
require_docker
NAME=m23-l03-registry
IMAGE=registry:3.0.0

if docker container inspect "$NAME" >/dev/null 2>&1; then
    echo "container $NAME already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull -q "$IMAGE" >/dev/null \
    || unrunnable "could not pull $IMAGE (offline?)."
docker run -d --name "$NAME" --label course=platform-engineering \
    -p 127.0.0.1::5000 "$IMAGE" >/dev/null
port=$(docker port "$NAME" 5000/tcp | head -1 | sed 's/.*://')
mkdir -p "$DRILL_DIR/.state"
echo "127.0.0.1:$port" >"$DRILL_DIR/.state/registry"
wait_for 20 check_http "http://127.0.0.1:$port/v2/" 200 || { echo "the registry did not come up." >&2; exit 1; }
echo "Chart registry: oci://127.0.0.1:$port/charts  (plain HTTP; address also in .state/registry)"
echo "Read README.md for the ticket."
