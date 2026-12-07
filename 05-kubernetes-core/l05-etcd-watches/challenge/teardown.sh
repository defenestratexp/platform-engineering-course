#!/usr/bin/env bash
# l05 teardown: removes everything setup.sh created.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m05-l05 --ignore-not-found --wait=true
echo "namespace m05-l05 removed."
