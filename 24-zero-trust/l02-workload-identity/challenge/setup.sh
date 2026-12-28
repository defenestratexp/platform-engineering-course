#!/usr/bin/env bash
# l02 setup: creates (or reuses) the k3d cluster course-zt with SPIRE, deploys the
# workloads into m24-l02 and m24-l02-sandbox, and registers the entries the team wrote
# last sprint (they live in the SPIRE server's datastore, not in Kubernetes).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-zt/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
zt_up
for ns in m24-l02 m24-l02-sandbox; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists on $ZT_CLUSTER; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
zt_spire
for ns in m24-l02 m24-l02-sandbox; do
    kc create namespace "$ns" >/dev/null
    kc label namespace "$ns" course=platform-engineering >/dev/null
done
kc apply -f "$DRILL_DIR/manifests/workloads.yaml" >/dev/null
for d in m24-l02/orders m24-l02/payments m24-l02/reports m24-l02/debug m24-l02-sandbox/orders; do
    kc -n "${d%/*}" rollout status "deploy/${d#*/}" --timeout=180s >/dev/null \
        || { echo "deployment $d did not become ready" >&2; exit 1; }
done

ALIAS=spiffe://zt.example/ns/spire/sa/spire-agent
TD=spiffe://zt.example
entry() { zt_spire_cli entry create "$@" >/dev/null; }
entry -parentID "$ALIAS" -spiffeID "$TD/ns/m24-l02/sa/orders" \
    -selector k8s:ns:m24-l02 -selector k8s:sa:order
entry -parentID "$ALIAS" -spiffeID "$TD/ns/m24-l02/sa/payments" \
    -selector k8s:ns:m24-l02 -x509SVIDTTL 86400
# copied from the old cluster's runbook
entry -parentID "$TD/spire/agent/k8s_psat/course-zt-old/6f1d2c0e-4b7a-4e43-9a51-0c2d8e1f7a35" \
    -spiffeID "$TD/ns/m24-l02/sa/reports" \
    -selector k8s:ns:m24-l02 -selector k8s:sa:reports

echo
echo "Workloads are running in m24-l02 and m24-l02-sandbox on cluster $ZT_CLUSTER (context $DRILL_KUBE_CONTEXT)."
echo "SPIRE server CLI: kubectl --context $DRILL_KUBE_CONTEXT -n spire exec spire-server-0 -- /opt/spire/bin/spire-server entry show"
echo "Read README.md."
