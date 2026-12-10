#!/usr/bin/env bash
# l03 teardown: deletes the three namespaces setup.sh created. Your work/ is kept.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m21-l03-shop m21-l03-search m21-l03-shared --ignore-not-found --wait=true
echo "namespaces m21-l03-* removed (work/ kept; delete it yourself to start over)."
