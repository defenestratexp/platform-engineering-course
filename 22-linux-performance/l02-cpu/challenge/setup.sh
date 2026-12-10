#!/usr/bin/env bash
# l02 setup: namespace m22-l02 with the quote Deployment (2 replicas), its Service, the
# team's ResourceQuota, and a loadgen Pod that verify.sh uses to measure latency.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m22-l02
M="$DRILL_DIR/manifests"
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
kc -n "$NS" create configmap quote-app --from-file=quote.py="$M/quote.py" >/dev/null
kc -n "$NS" create configmap loadgen --from-file=loadgen.py="$M/loadgen.py" >/dev/null
kc apply -f "$M/quote.yaml" >/dev/null
kc -n "$NS" rollout status deploy/quote --timeout=180s >/dev/null
kc -n "$NS" wait --for=condition=Ready pod/loadgen --timeout=180s >/dev/null
cat <<MSG

Namespace $NS is running. Measure it the way verify.sh does:

  kubectl --context k3d-practice -n $NS exec loadgen -- python3 /lg/loadgen.py http://quote/ 3 60

(3 requests per second for 20 seconds; prints p50/p95/p99 in milliseconds.)
MSG
