#!/usr/bin/env bash
# m06-l05 setup: two apps behind the cluster's bundled Traefik, routed by an Ingress
# that was merged with faults. Also issues a small private CA and a server
# certificate into work/pki/, the way a security team would hand them over.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd openssl
NS=m06-l05

if kc get namespace "$NS" >/dev/null 2>&1 || [ -d "$DRILL_DIR/work" ]; then
    echo "namespace $NS or work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc get ingressclass traefik >/dev/null 2>&1 \
    || unrunnable "IngressClass 'traefik' not found. This challenge needs the Traefik that k3d/k3s installs by default."

W="$DRILL_DIR/work"
mkdir -p "$W/pki"
(
    cd "$W/pki"
    umask 077
    openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
        -keyout ca.key -out ca.crt -subj "/O=Example Shop/CN=Example Shop Internal CA" \
        -addext "basicConstraints=critical,CA:true" \
        -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
    cat > shop.ext <<'X'
basicConstraints = CA:false
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:shop.example.test, DNS:api.example.test
X
    openssl req -new -newkey rsa:2048 -nodes -keyout shop.key -out shop.csr \
        -subj "/O=Example Shop/CN=shop.example.test" 2>/dev/null
    openssl x509 -req -in shop.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
        -sha256 -days 365 -extfile shop.ext -out shop.crt 2>/dev/null
    rm -f shop.csr shop.ext ca.srl ca.key
    chmod 0644 ca.crt shop.crt
)

# Record Traefik's own config generation: the grader checks it was left alone.
kc -n kube-system get deploy traefik -o jsonpath='{.metadata.generation}' > "$W/.traefik-generation" 2>/dev/null || true

kc create namespace "$NS" >/dev/null
kc apply -f "$DRILL_DIR/manifests/apps.yaml" >/dev/null
kc apply -f "$DRILL_DIR/manifests/ingress.yaml" >/dev/null
kc -n "$NS" rollout status deploy/storefront --timeout=120s >/dev/null
kc -n "$NS" rollout status deploy/catalog-api --timeout=120s >/dev/null

echo "Starting state is up in namespace $NS."
echo "The certificate and key from the security team are in work/pki/ (shop.crt, shop.key);"
echo "clients trust work/pki/ca.crt. Read README.md for the ticket."
