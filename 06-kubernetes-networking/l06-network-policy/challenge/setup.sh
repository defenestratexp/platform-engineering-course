#!/usr/bin/env bash
# m06-l06 setup: a three-tier app (web, api, db) in m06-l06 and a monitoring
# namespace m06-l06-mon with a scraper (prometheus) and an unrelated pod (canary).
# No NetworkPolicies exist yet: everything can reach everything.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

for ns in m06-l06 m06-l06-mon; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
for ns in m06-l06 m06-l06-mon; do
    kc create namespace "$ns" >/dev/null
    kc -n "$ns" create configmap kit --from-file=kit.py="$DRILL_DIR/manifests/kit.py" >/dev/null
done
kc apply -f "$DRILL_DIR/manifests/workloads.yaml" >/dev/null
for d in web api db; do kc -n m06-l06 rollout status deploy/$d --timeout=120s >/dev/null; done
for d in prometheus canary; do kc -n m06-l06-mon rollout status deploy/$d --timeout=120s >/dev/null; done
mkdir -p "$DRILL_DIR/work"

echo "Workloads are up in m06-l06 and m06-l06-mon, with no NetworkPolicies."
echo "Write your policies in work/ and apply them. Read README.md for the contract."
