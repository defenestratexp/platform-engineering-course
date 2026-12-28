#!/usr/bin/env bash
# l05 teardown: deletes namespace m24-l05 (and everything in it). Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m24-l05 --ignore-not-found --wait=true >/dev/null
echo "namespace m24-l05 removed."
