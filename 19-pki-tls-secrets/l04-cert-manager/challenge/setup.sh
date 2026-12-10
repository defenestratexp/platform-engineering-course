#!/usr/bin/env bash
# l04 setup: creates (or reuses) the k3d cluster course-m19 with cert-manager, then applies
# the shop's manifests (copied to work/manifests/, the team's repo) into namespace m19-l04.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-m19/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd openssl
NS=m19-l04

if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: ./teardown.sh && rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own copy of work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi
m19_up
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists on $M19_CLUSTER; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
m19_cert_manager

if [ ! -d "$DRILL_DIR/work" ]; then
    mkdir -p "$DRILL_DIR/work"
    cp -r "$DRILL_DIR/starter/manifests" "$DRILL_DIR/work/manifests"
    # The trust bundle the shop's clients mount. Someone made it by hand when the shop
    # first got TLS, from the root CA the platform had at the time.
    T=$(mktemp -d)
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$T/k" \
        -subj '/O=Example Shop/CN=M19 Shop Root CA' -days 3650 -out "$T/ca.crt" 2>/dev/null
    {
        echo "# Trust bundle for clients of the shop's services: mount it and point TLS clients at ca.crt."
        echo "apiVersion: v1"
        echo "kind: ConfigMap"
        echo "metadata:"
        echo "  name: internal-ca"
        echo "  namespace: $NS"
        echo "data:"
        echo "  ca.crt: |"
        sed 's/^/    /' "$T/ca.crt"
    } >"$DRILL_DIR/work/manifests/30-trust.yaml"
    rm -rf "$T"
fi

kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
kc apply -f "$DRILL_DIR/work/manifests/" >/dev/null
for d in shop api; do kc -n "$NS" rollout status "deploy/$d" --timeout=180s >/dev/null || true; done
echo
echo "The shop is running in $NS on cluster $M19_CLUSTER (context $DRILL_KUBE_CONTEXT);"
echo "its repo is work/manifests/. The ingress answers on https://127.0.0.1:$M19_HTTPS_PORT. Read README.md."
