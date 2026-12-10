#!/usr/bin/env bash
# l03 teardown: deletes namespace m22-l03 (and with it the Job's scratch volumes).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m22-l03 --ignore-not-found --wait=true
echo "namespace m22-l03 removed (work/answers.json kept)."
