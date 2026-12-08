#!/usr/bin/env bash
# l04 setup: builds the incident in namespace m12-l04.
#   1. deploys the shop as it ran last week (pricing + orders v1) and waits for it to be healthy
#   2. applies release 2026.12.07-1, exactly as the deploy pipeline would
#   3. waits until the damage is visible, then pages you
# It also copies the release manifest and a postmortem template to work/ (git-ignored).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m12-l04
M="$DRILL_DIR/manifests"
W="$DRILL_DIR/work"

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$W"
[ -f "$W/postmortem.md" ] || cp "$DRILL_DIR/starter/postmortem.md" "$W/postmortem.md"
cp "$M/release.yaml" "$W/release.yaml"
now() { date -u +%H:%M:%S; }
log() { printf '%s  %s\n' "$(now)" "$*" | tee -a "$W/incident.log"; }
: > "$W/incident.log"

echo "Deploying last week's release (this takes a minute the first time)..."
kc create namespace "$NS" >/dev/null
kc -n "$NS" create configmap pricing-app --from-file=pricing.py="$M/pricing.py" >/dev/null
kc -n "$NS" create configmap orders-v1 --from-file=orders.py="$M/orders_v1.py" >/dev/null
kc -n "$NS" create configmap orders-v2 --from-file=orders.py="$M/orders_v2.py" >/dev/null
kc apply -f "$M/base.yaml" >/dev/null
kc -n "$NS" rollout status deploy/pricing --timeout=180s >/dev/null
kc -n "$NS" rollout status deploy/orders --timeout=180s >/dev/null
ok() { kc get --raw "/api/v1/namespaces/$NS/services/http:orders:http/proxy/orders?item=widget" >/dev/null 2>&1; }
wait_for 60 ok || { echo "the baseline did not come up healthy; check 'kubectl -n $NS get pods'." >&2; exit 1; }
log "baseline  release 2026.11.30-2 serving normally (orders v1, pricing)"

log "deploy    pipeline applies release 2026.12.07-1 (work/release.yaml)"
kc apply -f "$M/release.yaml" >/dev/null
kc -n "$NS" rollout status deploy/orders --timeout=180s >/dev/null || true
oom() {
    kc -n "$NS" get pods -l app=pricing \
        -o jsonpath='{.items[*].status.containerStatuses[*].lastState.terminated.reason}' 2>/dev/null | grep -q OOMKilled
}
wait_for 120 oom || true
log "deploy    pipeline reports: release 2026.12.07-1 rolled out (orders 2/2 ready)"
log "alert     [FIRING] OrdersAvailabilitySLOBurn severity=page service=orders namespace=$NS"
log "page      on-call (you) acknowledged the page"

cat <<MSG

You have been paged. The alert is in README.md ("The page"). Your notes and the
incident log are in work/:
  work/incident.log    what happened before you were paged, with UTC times
  work/release.yaml    the manifest the pipeline applied
  work/postmortem.md   fill this in once the service is healthy again
MSG
