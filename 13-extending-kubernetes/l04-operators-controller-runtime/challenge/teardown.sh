#!/usr/bin/env bash
# l04 teardown: removes every TenantNamespace (stripping finalizers first, since your
# operator may not be running to release them), the tenant namespaces, the CRD and
# namespace m13-l04. Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
RES=tenantnamespaces.l04.course.example.dev

if kc get crd "$RES" >/dev/null 2>&1; then
    for o in $(kc get "$RES" -o name 2>/dev/null); do
        kc patch "$o" --type merge -p '{"metadata":{"finalizers":null}}' >/dev/null 2>&1
        kc delete "$o" --ignore-not-found --wait=false >/dev/null 2>&1
    done
fi
tenant_ns=$(kc get namespaces -o name | grep '^namespace/m13-l04-' || true)
[ -z "$tenant_ns" ] || kc delete $tenant_ns --ignore-not-found --wait=true
kc delete crd "$RES" --ignore-not-found --wait=true
kc delete namespace m13-l04 --ignore-not-found --wait=true

left=$( { kc get namespaces -o name | grep -E '^namespace/m13-l04($|-)'; kc get crd -o name | grep '\.l04\.course\.example\.dev$'; } | wc -l)
[ "$left" -eq 0 ] || { echo "WARNING: $left m13-l04 object(s) remain." >&2; exit 1; }
echo "m13-l04: TenantNamespaces, tenant namespaces, CRD and namespace removed."
