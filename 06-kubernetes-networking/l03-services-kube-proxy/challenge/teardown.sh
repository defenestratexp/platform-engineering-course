#!/usr/bin/env bash
# l03 teardown: deletes namespace m06-l03 and any client container verify left behind.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
docker rm -f m06-l03-partner >/dev/null 2>&1
kc delete namespace m06-l03 --ignore-not-found --wait=true >/dev/null
echo "namespace m06-l03 removed."
