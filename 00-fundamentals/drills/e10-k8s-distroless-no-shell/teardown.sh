#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-e10 --ignore-not-found --wait=true
docker image rm course-drill/e10-pricing:1.0 >/dev/null 2>&1 || true
