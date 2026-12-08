#!/usr/bin/env bash
# l16-container-image teardown: removes the lab database container and the images verify.sh built.
# Your code in work/ is kept: delete work/ yourself to start the lesson over.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"
require_docker
"$NB_DB" down
imgs=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep '^course-m14-' || true)
[ -n "$imgs" ] && docker rmi -f $imgs >/dev/null && echo "removed images: $(echo $imgs)"
echo "work/ was left in place."
