#!/usr/bin/env bash
# f07 teardown: removes everything setup.sh created.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace f07 --ignore-not-found --wait=true
echo "namespace f07 removed."
