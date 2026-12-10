#!/usr/bin/env bash
# l03 teardown: removes the registry container and its address file. Leaves charts/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
docker rm -f m23-l03-registry >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/.state"
left=$(docker ps -aq --filter name=m23-l03-registry)
[ -z "$left" ] || { echo "WARNING: container m23-l03-registry is still there." >&2; exit 1; }
echo "registry container removed."
