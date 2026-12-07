#!/usr/bin/env bash
# m06-l05 verify: grades from the outside, as a browser would. Requests go to the
# cluster's Traefik over HTTPS, with each hostname pinned to the entry point
# (curl --resolve) and trusting ONLY work/pki/ca.crt. Every route in the spec must
# land on the right app, and each hostname must be served the right certificate.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd curl
require_cmd openssl
NS=m06-l05
W="$DRILL_DIR/work"
CA="$W/pki/ca.crt"

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
[ -f "$CA" ] || unrunnable "work/pki/ca.crt is missing. Run ./teardown.sh && ./setup.sh."

# Traefik's own configuration is shared by every team on the cluster: hands off.
if [ -f "$W/.traefik-generation" ]; then
    gen=$(kc -n kube-system get deploy traefik -o jsonpath='{.metadata.generation}' 2>/dev/null)
    [ "$gen" = "$(cat "$W/.traefik-generation")" ] \
        || fail "the kube-system/traefik Deployment was changed (generation $(cat "$W/.traefik-generation") -> $gen). The fix belongs in namespace $NS, not in the shared controller."
fi

# ---- find the HTTPS entry point -------------------------------------------------
# 1. A host port that the k3d load balancer publishes for 443, if the cluster was
#    created with one (k3d cluster create ... -p "8443:443@loadbalancer").
# 2. Otherwise a port-forward to the Traefik Service, which reaches the same proxy.
PORT=""
cluster=${DRILL_KUBE_CONTEXT#k3d-}
if command -v docker >/dev/null 2>&1; then
    PORT=$(docker port "k3d-${cluster}-serverlb" 443/tcp 2>/dev/null | sed -n 's/^0\.0\.0\.0:\([0-9]*\)$/\1/p' | head -1)
fi
PF_PID=""
cleanup() { [ -n "$PF_PID" ] && kill "$PF_PID" 2>/dev/null; rm -f "${PF_LOG:-}"; }
trap cleanup EXIT
if [ -z "$PORT" ]; then
    PF_LOG=$(mktemp)
    kc -n kube-system port-forward svc/traefik :443 >"$PF_LOG" 2>&1 &
    PF_PID=$!
    get_pf_port() { PORT=$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$PF_LOG" | head -1); [ -n "$PORT" ]; }
    wait_for 15 get_pf_port || unrunnable "could not port-forward to kube-system/traefik: $(head -2 "$PF_LOG")"
    get_pf_port
    info "entry point: kubectl port-forward to kube-system/traefik, local port $PORT"
else
    info "entry point: k3d load balancer, host port $PORT"
fi

# ---- the routing table ----------------------------------------------------------
# request <host> <path>  ->  sets CODE, BODY, CURL_RC, CURL_ERR
request() {
    local host=$1 path=$2 errf out
    errf=$(mktemp)
    out=$(curl -sS --max-time 5 --cacert "$CA" --resolve "$host:$PORT:127.0.0.1" \
        -w '\n%{http_code}' "https://$host:$PORT$path" 2>"$errf")
    CURL_RC=$?
    CURL_ERR=$(head -1 "$errf"); rm -f "$errf"
    CODE=${out##*$'\n'}
    BODY=${out%$'\n'*}
}

expect_app() {
    local host=$1 path=$2 app=$3 tries=0
    while :; do
        request "$host" "$path"
        if [ "$CURL_RC" -eq 0 ] && [ "$CODE" = 200 ] && [[ "$BODY" == "app=$app "* ]]; then
            info "ok   https://$host$path -> $app"
            return 0
        fi
        tries=$((tries + 1))
        [ $tries -ge 8 ] && break
        sleep 1
    done
    if [ "$CURL_RC" -ne 0 ]; then
        fail "https://$host$path: the client could not complete the request (curl exit $CURL_RC: $CURL_ERR)."
    fi
    fail "https://$host$path should be served by $app, got HTTP $CODE: '${BODY:-<empty>}'"
}

info "TLS + routing through the ingress controller"
expect_app shop.example.test /            storefront
expect_app shop.example.test /cart/42     storefront
expect_app shop.example.test /api         catalog-api
expect_app shop.example.test /api/items   catalog-api
expect_app api.example.test  /            catalog-api
expect_app api.example.test  /v1/items    catalog-api

# ---- the certificate each hostname is served -------------------------------------
for host in shop.example.test api.example.test; do
    leaf=$(openssl s_client -connect "127.0.0.1:$PORT" -servername "$host" </dev/null 2>/dev/null | openssl x509 2>/dev/null) \
        || fail "could not read the certificate served for $host."
    printf '%s\n' "$leaf" | openssl x509 -noout -ext subjectAltName 2>/dev/null | grep -q "DNS:$host" \
        || fail "the certificate served for $host does not list $host in its SAN."
    printf '%s\n' "$leaf" | openssl verify -CAfile "$CA" >/dev/null 2>&1 \
        || fail "the certificate served for $host is not the one issued by the shop CA."
    info "ok   certificate for $host"
done

pass "both hostnames route to the right apps over HTTPS with the issued certificate"
