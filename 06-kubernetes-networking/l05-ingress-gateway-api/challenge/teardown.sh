#!/usr/bin/env bash
# m06-l05 teardown: removes the namespace and work/.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m06-l05 --ignore-not-found --wait=true
rm -rf "$DRILL_DIR/work"
echo "namespace m06-l05 and work/ removed."
