#!/usr/bin/env bash
# l03 teardown: deletes the CRD, which deletes every TenantNamespace object with it.
# Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete customresourcedefinition tenantnamespaces.l03.course.example.dev --ignore-not-found --wait=true
left=$(kc get customresourcedefinitions -o name | grep -c '\.l03\.course\.example\.dev$' || true)
[ "$left" -eq 0 ] || { echo "WARNING: $left l03 CRD(s) remain." >&2; exit 1; }
echo "l03 CRD and all TenantNamespace objects removed."
