#!/usr/bin/env bash
# l02 teardown: deletes namespace m06-l02 (and the verify probe pod with it).
# Your work/ directory is kept.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m06-l02 --ignore-not-found --wait=true >/dev/null
echo "namespace m06-l02 removed."
