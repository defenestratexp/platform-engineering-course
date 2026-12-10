#!/usr/bin/env bash
# l05 setup: creates (or reuses) the k3d cluster course-m19 with External Secrets Operator,
# fills the stand-in secret manager (namespace m19-l05-sm) with generated values, and
# applies the platform's and the two teams' manifests (copied to work/manifests/).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-m19/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd openssl
NAMESPACES="m19-l05-sm m19-l05-payments m19-l05-catalog"

if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: ./teardown.sh && rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own copy of work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi
m19_up
for ns in $NAMESPACES; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists on $M19_CLUSTER; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
m19_eso

[ -d "$DRILL_DIR/work" ] || { mkdir -p "$DRILL_DIR/work"; cp -r "$DRILL_DIR/starter/manifests" "$DRILL_DIR/work/manifests"; }
for ns in $NAMESPACES; do
    kc create namespace "$ns" >/dev/null
    kc label namespace "$ns" course=platform-engineering >/dev/null
done

# The secret manager's entries. Each team created its own; the values never touch the repo.
entry() { # <name> <owner>
    kc -n m19-l05-sm create secret generic "$1" --from-literal=value="$(openssl rand -hex 20)" >/dev/null
    kc -n m19-l05-sm label secret "$1" owner="$2" >/dev/null
}
entry payments-db-password payments
entry payments-api-key payments
entry catalog-db-password catalog

kc apply -f "$DRILL_DIR/work/manifests/" >/dev/null
for d in m19-l05-payments/payments m19-l05-catalog/catalog; do
    kc -n "${d%/*}" rollout status "deploy/${d#*/}" --timeout=180s >/dev/null || true
done
echo
echo "Two teams on cluster $M19_CLUSTER (context $DRILL_KUBE_CONTEXT): m19-l05-payments and m19-l05-catalog."
echo "The secret manager stand-in is m19-l05-sm; the repo is work/manifests/. Read README.md."
