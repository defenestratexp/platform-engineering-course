#!/usr/bin/env bash
# f10 teardown: removes everything setup.sh created.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace f10 --ignore-not-found --wait=true
echo "namespace f10 removed."
