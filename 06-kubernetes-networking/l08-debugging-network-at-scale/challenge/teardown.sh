#!/usr/bin/env bash
# m06-l08 teardown: removes everything setup.sh created.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m06-l08 --ignore-not-found --wait=true
echo "namespace m06-l08 removed."
