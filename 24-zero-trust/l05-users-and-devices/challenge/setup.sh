#!/usr/bin/env bash
# l05 setup: creates namespace m24-l05 with the IdP (Dex), the internal wiki and a browser
# pod, copies the proxy config to work/proxy.yaml and applies it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m24-l05
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi
mkdir -p "$DRILL_DIR/work"
[ -f "$DRILL_DIR/work/proxy.yaml" ] || cp "$DRILL_DIR/starter/proxy.yaml" "$DRILL_DIR/work/proxy.yaml"
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
kc apply -f "$DRILL_DIR/manifests/idp-and-app.yaml" >/dev/null
kc -n "$NS" rollout status deploy/dex --timeout=180s >/dev/null
kc apply -f "$DRILL_DIR/work/proxy.yaml" >/dev/null
for d in wiki-app browser oauth2-proxy; do
    kc -n "$NS" rollout status "deploy/$d" --timeout=180s >/dev/null \
        || { echo "deployment $NS/$d did not become ready" >&2; exit 1; }
done
echo "The wiki is behind the proxy at http://wiki.m24-l05.svc.cluster.local/ (from inside the cluster)."
echo "Your files go in work/. Read README.md."
