#!/usr/bin/env bash
# l13-embed-single-binary teardown: removes the lab database container.
# Your code in work/ is kept: delete work/ yourself to start the lesson over.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"
require_docker
"$NB_DB" down
echo "work/ was left in place."
