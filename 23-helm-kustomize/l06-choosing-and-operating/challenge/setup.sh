#!/usr/bin/env bash
# l06 setup: the orders service as it runs today. Creates namespace m23-l06, the database
# Secret the platform's secret sync would create (orders-db), and installs released chart
# orders 1.0.0 (which brings the BackupPolicy CRD). Records the Deployment's UID in .state/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
NS=m23-l06
CRD=backuppolicies.ops.m23-l06.example.com
hc() { helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" "$@"; }

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc delete crd "$CRD" --ignore-not-found >/dev/null 2>&1 || true
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null

# What an external-secrets controller would maintain: the chart only references it.
pw="db-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
kc -n "$NS" create secret generic orders-db --from-literal=password="$pw" >/dev/null
kc -n "$NS" label secret orders-db course=platform-engineering app.kubernetes.io/managed-by=secret-sync >/dev/null

hc install orders "$DRILL_DIR/released/orders-1.0.0" --wait --timeout 180s >/dev/null
mkdir -p "$DRILL_DIR/.state"
kc -n "$NS" get deploy orders -o jsonpath='{.metadata.uid}' >"$DRILL_DIR/.state/deployment-uid"
echo
hc list
echo
echo "orders 1.0 is running. The 2.0 chart is in chart/orders. Read README.md for the ticket."
