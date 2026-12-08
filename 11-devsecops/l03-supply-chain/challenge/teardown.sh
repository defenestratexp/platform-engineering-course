#!/usr/bin/env bash
# l03 teardown: removes the registry container (and everything pushed to it) and the
# local localhost:5011/m11/* images. Leaves work/ (your keys and files) and .cache/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
docker rm -f course-registry-m11 >/dev/null 2>&1 && echo "registry course-registry-m11 removed."
imgs=$(docker image ls --format '{{.Repository}}:{{.Tag}}' | grep -E '^localhost:5011/m11/' || true)
[ -z "$imgs" ] || docker image rm -f $imgs >/dev/null 2>&1
echo "localhost:5011/m11/* images removed. work/ and .cache/ are left in place."
