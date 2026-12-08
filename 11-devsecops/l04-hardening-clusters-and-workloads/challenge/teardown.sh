#!/usr/bin/env bash
# l04 teardown: deletes both namespaces (everything in them goes too). Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m11-l04 m11-l04-edge --ignore-not-found --wait=true
echo "m11-l04 and m11-l04-edge removed."
