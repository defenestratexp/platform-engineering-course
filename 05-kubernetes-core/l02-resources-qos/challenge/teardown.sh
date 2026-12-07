#!/usr/bin/env bash
# l02 teardown: removes the namespace and everything in it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m05-l02 --ignore-not-found --wait=true
echo "namespace m05-l02 removed."
