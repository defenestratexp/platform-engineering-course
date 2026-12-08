#!/usr/bin/env bash
# l02 setup: four namespaces (two teams, an ingress gateway, and one with no team), and
# the starter CRD and renderer copied to work/ (git-ignored). Your work/ is never
# overwritten. The CRD itself is installed by you (and by verify.sh) from work/crd.yaml.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

mkns() { # mkns NAME [label=value ...]
    local ns=$1; shift
    kc get namespace "$ns" >/dev/null 2>&1 || kc create namespace "$ns" >/dev/null
    kc label namespace "$ns" --overwrite course=platform-engineering lesson=m15-l02 "$@" >/dev/null
    echo "namespace/$ns ready"
}
mkns m15-l02-payments platform.example.dev/team=payments
mkns m15-l02-search   platform.example.dev/team=search
mkns m15-l02-gateway  platform.example.dev/role=gateway
mkns m15-l02-orphan

if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter CRD and renderer copied to work/."
fi
echo
echo "Next: kubectl apply --server-side -f work/crd.yaml, then kubectl apply -f samples/"
