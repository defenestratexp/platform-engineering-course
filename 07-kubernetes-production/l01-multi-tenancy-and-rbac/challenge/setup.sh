#!/usr/bin/env bash
# l01 setup: two tenant namespaces, a few workloads, and the tenant RBAC as it stands
# today (copied to work/ for you to fix, then applied).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

for ns in m07-l01-payments m07-l01-search; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own copy of work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi

for t in payments search; do
    kc create namespace "m07-l01-$t"
    kc label namespace "m07-l01-$t" course=platform-engineering tenant="$t"
    kc -n "m07-l01-$t" create deployment "$t-api" --image=busybox:1.36.1 -- sleep 86400
    kc -n "m07-l01-$t" create secret generic "$t-db" --from-literal=password="$t-not-a-real-password"
done

if [ ! -d "$DRILL_DIR/work" ]; then
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR"/starter/*.yaml "$DRILL_DIR/work/"
fi
kc apply -f "$DRILL_DIR/work/"
echo
echo "Tenants are onboarded. The RBAC and guardrails are in work/. Read README.md."
