#!/usr/bin/env bash
# l01 teardown: deletes the namespace and work/, and reports any node that is
# still cordoned (a drain you ran by hand and never undid) so you can uncordon it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
NS=m09-l01
if command -v kubectl >/dev/null 2>&1 && kc get --raw /readyz >/dev/null 2>&1; then
    kc delete namespace "$NS" --ignore-not-found --wait=false >/dev/null
    cordoned=$(kc get nodes -o jsonpath='{range .items[?(@.spec.unschedulable==true)]}{.metadata.name}{" "}{end}')
    if [ -n "$cordoned" ]; then
        echo "Note: these nodes are cordoned: $cordoned"
        echo "If you cordoned them during this lesson, run: kubectl uncordon $cordoned"
    fi
fi
rm -rf "$DRILL_DIR/work"
echo "Namespace $NS and work/ removed."
