#!/usr/bin/env bash
# l03 setup: copies the store's manifests and firewall rule into work/. If the
# practice cluster is up, also creates namespace m09-l03, used only as the
# target of verify.sh's server-side dry run (nothing is deployed into it).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "Python's yaml module is missing (pip install pyyaml, or apt install python3-yaml)."
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/." "$WORK/"
if command -v kubectl >/dev/null 2>&1 && kc get --raw /readyz >/dev/null 2>&1; then
    if [ "$(kc get namespace m09-l03 -o jsonpath='{.status.phase}' 2>/dev/null)" = "Terminating" ]; then
        echo "Waiting for the previous m09-l03 namespace to finish deleting..."
        kc wait --for=delete namespace/m09-l03 --timeout=180s >/dev/null 2>&1 \
            || unrunnable "namespace m09-l03 is stuck terminating; check: kubectl get ns m09-l03 -o yaml"
    fi
    kc create namespace m09-l03 >/dev/null 2>&1 || true
    kc label namespace m09-l03 course=platform-engineering --overwrite >/dev/null
    if kc get crd httproutes.gateway.networking.k8s.io >/dev/null 2>&1; then
        echo "Gateway API CRDs found: verify.sh will also dry-run the objects against the API server."
    else
        echo "No Gateway API CRDs on the cluster: verify.sh will grade the offline model only."
    fi
else
    echo "Cluster '$DRILL_KUBE_CONTEXT' not reachable: verify.sh will grade the offline model only."
fi
echo "Ready. The store's manifests are in work/. Read README.md for the ticket."
