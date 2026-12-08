#!/usr/bin/env bash
# l04 teardown: removes the namespace setup.sh created. Your work/ is kept.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m12-l04 --ignore-not-found --wait=true
echo "namespace m12-l04 removed (work/ kept; delete it yourself to start over)."
