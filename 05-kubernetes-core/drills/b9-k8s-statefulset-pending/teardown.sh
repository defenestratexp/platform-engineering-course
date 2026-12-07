#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b9 --ignore-not-found --wait=true
# A StorageClass is cluster-scoped, so the namespace delete cannot take it with it.
# The practice cluster has no class of this name unless one was made for this drill.
kc delete storageclass fast-ssd --ignore-not-found
