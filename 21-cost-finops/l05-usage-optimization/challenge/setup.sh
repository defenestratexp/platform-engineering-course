#!/usr/bin/env bash
# l05 setup: builds namespace m21-l05 as the storefront team runs it today (web, api,
# reports, a ledger StatefulSet with its volume, and the volume left over from a migration
# job), then writes a token into the ledger's volume so verify.sh can tell whether the
# ledger's data survived. State for verify.sh goes in work/ (git-ignored).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m21-l05
M="$DRILL_DIR/manifests"
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
echo "Building $NS (about a minute)..."
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
kc -n "$NS" create configmap shop-app --from-file=app.py="$M/app.py" >/dev/null
kc apply -f "$M/shop.yaml" >/dev/null
kc -n "$NS" wait --for=condition=complete job/ledger-migration --timeout=180s >/dev/null
kc -n "$NS" delete job ledger-migration --wait=true >/dev/null   # finished in August; only its volume is left
for w in deploy/web deploy/api deploy/reports statefulset/ledger; do
    kc -n "$NS" rollout status "$w" --timeout=180s >/dev/null
done
mkdir -p "$DRILL_DIR/work"
token="ledger-$(date +%s)-$RANDOM"
kc -n "$NS" exec ledger-0 -- sh -c "echo $token > /data/token"
echo "$token" > "$DRILL_DIR/work/.ledger-token"
cat <<MSG

Namespace $NS is running. Start with:

  kubectl --context k3d-practice -n $NS get deploy,sts,svc,pvc
  ./verify.sh      # prints the namespace's monthly cost, item by item, before it fails

The usage data and prices are in data/.
MSG
