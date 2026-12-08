#!/usr/bin/env bash
# l03 teardown: removes the namespace and everything in it. Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m07-l03 --ignore-not-found --wait=true
echo "namespace m07-l03 removed."
