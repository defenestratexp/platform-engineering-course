#!/usr/bin/env bash
# l07 teardown: removes everything setup.sh and verify.sh created. Your work/ files stay.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m05-l07 --ignore-not-found --wait=true
echo "namespace m05-l07 removed."
