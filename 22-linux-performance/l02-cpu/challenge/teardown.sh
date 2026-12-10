#!/usr/bin/env bash
# l02 teardown: deletes namespace m22-l02.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m22-l02 --ignore-not-found --wait=true
echo "namespace m22-l02 removed."
