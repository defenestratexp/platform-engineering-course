#!/usr/bin/env bash
# l04 setup: namespace m13-l04 with the shared tenant-registry ConfigMap, the
# TenantNamespace CRD (manifests/crd.yaml, group l04.course.example.dev), and the starter
# module copied to work/ (git-ignored). Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m13-l04

if ! kc get namespace "$NS" >/dev/null 2>&1; then
    kc create namespace "$NS"
    kc label namespace "$NS" course=platform-engineering lesson=m13-l04 >/dev/null
fi
if ! kc -n "$NS" get configmap tenant-registry >/dev/null 2>&1; then
    kc -n "$NS" create configmap tenant-registry --from-literal=legacy-tenant=ops
    kc -n "$NS" label configmap tenant-registry course=platform-engineering >/dev/null
fi
kc apply --server-side -f "$DRILL_DIR/manifests/crd.yaml"
kc wait --for=condition=Established crd/tenantnamespaces.l04.course.example.dev --timeout=30s
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter module copied to work/."
fi
echo
echo "Ready. cd work && go run . (then, in another terminal, kubectl apply a TenantNamespace)"
