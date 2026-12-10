#!/usr/bin/env bash
# l01 setup: installs release "ledger" in m23-l01 and then replays the last two days of
# its deploy history: a good install, a failed upgrade, and a retry whose pipeline runner
# was killed half-way through. Takes about a minute.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
NS=m23-l01
REL=ledger
CHART="$DRILL_DIR/chart/ledger"
hc() { helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" "$@"; }

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null

# The chart and values as they were on release day. setup.sh works from its own copy,
# so your edits to chart/ and deploy/ don't change the history it replays.
SNAP=$(mktemp -d)
trap 'rm -rf "$SNAP"' EXIT
cp -r "$DRILL_DIR/chart/ledger" "$SNAP/ledger"
cat >"$SNAP/values-1.0.yaml" <<'V'
version: "1.0"
V
cat >"$SNAP/values-1.1.yaml" <<'V'
version: "1.1"
probe:
  path: /ready
V

echo "revision 1: ledger 1.0, installed by hand with three replicas for the launch"
hc install "$REL" "$SNAP/ledger" -f "$SNAP/values-1.0.yaml" --set replicaCount=3 \
    --wait --timeout 180s >/dev/null

echo "revision 2: the pipeline upgrades to 1.1 (this one fails, on purpose)"
hc upgrade "$REL" "$SNAP/ledger" -f "$SNAP/values-1.1.yaml" --wait --timeout 25s >/dev/null 2>&1 || true

echo "revision 3: a retry with a long timeout, whose runner is killed mid-upgrade"
hc upgrade "$REL" "$SNAP/ledger" -f "$SNAP/values-1.1.yaml" --wait --timeout 10m >/dev/null 2>&1 &
pid=$!
for _ in $(seq 1 60); do
    st=$(kc -n "$NS" get secret -l owner=helm,name="$REL",version=3 -o jsonpath='{.items[0].metadata.labels.status}' 2>/dev/null || true)
    [ "$st" = pending-upgrade ] && break
    sleep 1
done
sleep 2
kill -9 "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true
[ "${st:-}" = pending-upgrade ] || { echo "setup could not reproduce the interrupted upgrade (status '${st:-none}')." >&2; exit 1; }

echo
hc history "$REL" || true
echo
echo "Release ledger is in the state the on-call engineer found it. Read README.md."
