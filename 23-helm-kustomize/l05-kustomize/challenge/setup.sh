#!/usr/bin/env bash
# l05 setup: creates the namespaces the dev and prod overlays deploy to. The Kustomize tree
# is in app/; nothing is applied until you (or verify.sh) apply it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
for ns in m23-l05-dev m23-l05-prod; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
for ns in m23-l05-dev m23-l05-prod; do
    kc create namespace "$ns" >/dev/null
    kc label namespace "$ns" course=platform-engineering >/dev/null
done
echo "Namespaces m23-l05-dev and m23-l05-prod are ready. Read README.md for the ticket."
