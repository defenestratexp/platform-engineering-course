#!/usr/bin/env bash
# l02 teardown: deletes the m15-l02-* namespaces (with every WebService and generated
# object in them) and the WebService CRD. Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
CRD=webservices.l02.course.example.dev

nss=$(kc get namespaces -o name | grep '^namespace/m15-l02-' || true)
[ -z "$nss" ] || kc delete $nss --ignore-not-found --wait=true
kc delete crd "$CRD" --ignore-not-found --wait=true
for c in $(kc get crd -l course=platform-engineering -o name | grep '\.l02\.course\.example\.dev$' || true); do
    kc delete "$c" --ignore-not-found --wait=true
done

left=$( { kc get namespaces -o name | grep '^namespace/m15-l02-'; kc get crd -o name | grep '\.l02\.course\.example\.dev$'; } | wc -l)
[ "$left" -eq 0 ] || { echo "WARNING: $left m15-l02 object(s) remain." >&2; exit 1; }
echo "m15-l02: namespaces and the WebService CRD removed."
