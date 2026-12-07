#!/usr/bin/env bash
# Builds the fake tool images for p4-toolenv-cli. Idempotent; needs only busybox:1.36.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
for v in 1.0.0 1.1.0; do
    docker build -q --build-arg FAKE_VERSION=$v -t toolenv-test/fake:$v "$DRILL_DIR/fake-image" >/dev/null
done
docker tag toolenv-test/fake:1.1.0 toolenv-test/fake:latest
echo "Built toolenv-test/fake:1.0.0, :1.1.0 and :latest. Try:"
echo "  docker run --rm toolenv-test/fake:1.0.0 terraform plan -var 'a=b c'"
