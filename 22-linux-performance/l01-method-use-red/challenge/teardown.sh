#!/usr/bin/env bash
# l01 teardown: removes container m22-l01 and the scenario files. Your answer is kept.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
docker rm -f m22-l01 >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/work/box"
echo "container m22-l01 removed (work/answer.json kept)."
