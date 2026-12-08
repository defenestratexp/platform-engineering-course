#!/usr/bin/env bash
# l02 teardown: removes namespace m13-l02. Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m13-l02 --ignore-not-found --wait=true
echo "m13-l02 removed."
