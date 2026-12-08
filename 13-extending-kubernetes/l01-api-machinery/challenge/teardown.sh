#!/usr/bin/env bash
# l01 teardown: removes the namespace (and the one cluster-scoped object a wrong answer to
# the "refuse cluster-scoped objects" case could have created). Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m13-l01 m13-l01-must-not-exist --ignore-not-found --wait=true
left=$(kc get namespaces -o name | grep -c '^namespace/m13-l01' || true)
[ "$left" -eq 0 ] || { echo "WARNING: $left m13-l01 namespace(s) remain." >&2; exit 1; }
echo "m13-l01 removed."
