#!/usr/bin/env bash
# l03 setup: starts a local OCI registry (container course-registry-m11 on
# 127.0.0.1:5011), pulls the base image the starter Dockerfile uses, makes sure cosign is
# available (from PATH, or a pinned release downloaded into .cache/), and copies the
# starter files to work/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/tools.sh"
require_docker
require_cmd curl
require_cmd jq
REGISTRY_IMAGE='registry:3@sha256:29172d09b5bc18e830ee72cb587f969766f6305b479daacab52575e1bbc27469'

need_cosign
echo "cosign: $COSIGN"

if docker container inspect course-registry-m11 >/dev/null 2>&1; then
    docker start course-registry-m11 >/dev/null
    echo "registry course-registry-m11 already exists; started it."
else
    if ! docker image inspect "$REGISTRY_IMAGE" >/dev/null 2>&1; then
        docker pull -q "$REGISTRY_IMAGE" >/dev/null 2>&1 \
            || unrunnable "could not pull the registry image (offline?): $REGISTRY_IMAGE"
    fi
    docker run -d --name course-registry-m11 --label course=platform-engineering \
        -p 127.0.0.1:5011:5000 "$REGISTRY_IMAGE" >/dev/null \
        || unrunnable "could not start the registry. Is port 5011 already in use?"
fi
wait_for 20 check_http http://127.0.0.1:5011/v2/ 200 || unrunnable "the registry on 127.0.0.1:5011 did not come up."
echo "registry: localhost:5011 (container course-registry-m11)"

# The starter Dockerfile builds FROM alpine:3.22. Pull it now so the rest works offline.
docker image inspect alpine:3.22 >/dev/null 2>&1 || docker pull -q alpine:3.22 >/dev/null 2>&1 \
    || unrunnable "could not pull alpine:3.22 (offline?)."

if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter files copied to work/."
fi
case "$COSIGN" in "$DRILL_DIR"/*) echo; echo "cosign is not on your PATH. In your shell: alias cosign=$COSIGN" ;; esac
