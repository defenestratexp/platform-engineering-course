#!/usr/bin/env bash
# l05 teardown: removes the source and restore namespaces (and their volumes). Leaves
# work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m07-l05 m07-l05-restore --ignore-not-found --wait=true
echo "namespaces m07-l05 and m07-l05-restore removed."
