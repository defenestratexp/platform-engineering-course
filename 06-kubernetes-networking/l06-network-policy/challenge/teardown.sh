#!/usr/bin/env bash
# m06-l06 teardown: removes both namespaces. Your work/ directory is kept.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m06-l06 m06-l06-mon --ignore-not-found --wait=true
echo "namespaces m06-l06 and m06-l06-mon removed (work/ kept)."
