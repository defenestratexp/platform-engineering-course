#!/usr/bin/env bash
# l05 teardown: deletes namespace m21-l05 and its volumes. Your work/ is kept.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m21-l05 --ignore-not-found --wait=true
echo "namespace m21-l05 removed (work/ kept; delete it yourself to start over)."
