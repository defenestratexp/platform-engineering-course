#!/usr/bin/env bash
# l05 teardown: deletes the dev and prod namespaces (and so everything applied to them).
# Leaves app/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m23-l05-dev m23-l05-prod m23-l05-staging --ignore-not-found --wait=true
echo "namespaces m23-l05-dev and m23-l05-prod removed."
