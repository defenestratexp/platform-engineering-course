#!/usr/bin/env bash
# l04 teardown: deletes namespace m06-l04 and the rendered manifests in work/.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m06-l04 --ignore-not-found --wait=true >/dev/null
rm -f "$DRILL_DIR"/work/10-ns-dns.yaml "$DRILL_DIR"/work/20-inventory.yaml "$DRILL_DIR"/work/30-orders.yaml
rmdir "$DRILL_DIR/work" 2>/dev/null
echo "namespace m06-l04 removed."
