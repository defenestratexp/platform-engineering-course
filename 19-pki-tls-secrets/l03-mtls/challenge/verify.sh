#!/usr/bin/env bash
# l03 verify: attacks ledger the way the pentest did, and more. It mints its own client
# certificates (from the workload identity CA, from the web CA, from a CA nobody trusts)
# and calls ledger with each; then it runs orders' real client, once against ledger and
# once against two impostor servers on 127.0.0.1:19302.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m19/pem.sh"
require_cmd openssl
require_cmd python3
require_cmd curl
cd "$DRILL_DIR"
S=.state
[ -s "$S/web-ca.key" ] && [ -s "$S/workload-ca.key" ] || fail "setup has not been run (.state/ is incomplete). Run ./setup.sh."
LEDGER=ledger.m19.test:19301
ORDERS_ID=spiffe://m19.test/ns/shop/sa/orders

T=$(mktemp -d)
IPID=""
stop_impostor() { [ -n "$IPID" ] && { kill "$IPID" 2>/dev/null; wait "$IPID" 2>/dev/null; IPID=""; }; }
trap 'stop_impostor; rm -rf "$T"' EXIT
FAILS=()

port_open 127.0.0.1 19301 || fail "ledger is not running on 127.0.0.1:19301 (./serve.sh status; .run/ledger.log)."

# mint <name> <ca crt> <ca key> <subject> <san> <eku> : $T/<name>.crt/.key
mint() {
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$T/$1.key" 2>/dev/null
    openssl req -new -key "$T/$1.key" -subj "$4" -out "$T/$1.csr" 2>/dev/null
    printf 'basicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=%s\nsubjectAltName=%s\n' "$6" "$5" >"$T/$1.ext"
    openssl x509 -req -in "$T/$1.csr" -CA "$2" -CAkey "$3" -set_serial "0x$(openssl rand -hex 8)" \
        -days 1 -extfile "$T/$1.ext" -out "$T/$1.crt" 2>/dev/null
}
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$T/rogue-ca.key" 2>/dev/null
openssl req -x509 -new -key "$T/rogue-ca.key" -subj "/CN=Totally Legit CA" -days 2 -out "$T/rogue-ca.crt" 2>/dev/null
WL=("$S/workload-ca.crt" "$S/workload-ca.key")
WEB=("$S/web-ca.crt" "$S/web-ca.key")
mint wl-reporting "${WL[@]}" "/CN=reporting" "URI:spiffe://m19.test/ns/shop/sa/reporting" clientAuth
mint wl-cn-orders "${WL[@]}" "/CN=orders" "URI:spiffe://m19.test/ns/shop/sa/reporting" clientAuth
mint wl-canary "${WL[@]}" "/CN=orders-canary" "URI:spiffe://m19.test/ns/shop/sa/orders-canary" clientAuth
mint web-orders "${WEB[@]}" "/CN=orders" "URI:$ORDERS_ID" clientAuth
cat "$S/web-ca.crt" >>"$T/web-orders.crt"   # send the chain, as a real client would
mint rogue-orders "$T/rogue-ca.crt" "$T/rogue-ca.key" "/CN=orders" "URI:$ORDERS_ID" clientAuth

# call [cert name]: prints the HTTP status ledger returns (000 = no HTTP answer at all)
call() {
    local args=(-s -o "$T/body" -w '%{http_code}' --max-time 10 --cacert work/pki/web-root.crt
                --resolve "$LEDGER:127.0.0.1" -H 'X-Service-Name: orders')
    [ -n "${1:-}" ] && args+=(--cert "$T/$1.crt" --key "$T/$1.key")
    curl "${args[@]}" "https://$LEDGER/balance" 2>/dev/null || true
}

code=$(call)
[ "$code" = 000 ] || FAILS+=("a caller with no client certificate (just an X-Service-Name: orders header) got an HTTP $code from ledger; it should not get past the handshake.")
code=$(call web-orders)
[ "$code" = 200 ] && FAILS+=("a client certificate from the WEB issuing CA, claiming orders' identity, was accepted. That CA issues every server certificate in the company; it doesn't vouch for workload identities.")
code=$(call rogue-orders)
[ "$code" = 200 ] && FAILS+=("a client certificate from a CA nobody trusts was accepted.")
code=$(call wl-reporting)
case "$code" in
    403) ;;
    200) FAILS+=("the reporting workload (spiffe://m19.test/ns/shop/sa/reporting) was allowed to read balances; only orders may.") ;;
    000) FAILS+=("a valid workload-identity certificate for reporting didn't get past the handshake; ledger must accept certificates from the workload identity CA (in work/pki/) and then refuse reporting with a 403.") ;;
    *) FAILS+=("the reporting workload got HTTP $code; expected 403.") ;;
esac
code=$(call wl-cn-orders)
[ "$code" = 200 ] && FAILS+=("a certificate with CN=orders but the SPIFFE ID of reporting was allowed. The identity is the URI SAN, not the CN.")
code=$(call wl-canary)
[ "$code" = 200 ] && FAILS+=("spiffe://m19.test/ns/shop/sa/orders-canary was allowed: a prefix match is not an identity check.")

# orders' own certificate, as its configuration presents it
conf=work/orders-client.json
cfg() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("" if v is None else v)' "$conf" "$1" 2>/dev/null; }
ocert=$(cfg cert); okey=$(cfg key)
if [ -z "$ocert" ] || [ ! -s "$ocert" ]; then
    FAILS+=("orders' client configuration presents no client certificate.")
else
    pem_split "$ocert" "$T/oc" >/dev/null
    leaf="$T/oc/0.pem"
    openssl verify -purpose sslclient -CAfile "$S/workload-ca.crt" "$leaf" >/dev/null 2>&1 \
        || FAILS+=("orders' client certificate is not a valid client certificate from the workload identity CA: $(openssl verify -purpose sslclient -CAfile "$S/workload-ca.crt" "$leaf" 2>&1 | grep -i error | head -1)")
    san=$(cert_ext "$leaf" subjectAltName)
    [ "$san" = "URI:$ORDERS_ID" ] || FAILS+=("orders' certificate should carry exactly one SAN, URI:$ORDERS_ID (got: ${san:-none}).")
    days=$(cert_lifetime_days "$leaf")
    [ "$days" -le 7 ] || FAILS+=("orders' certificate is valid for $days days; workload certificates here live 7 days at most.")
    case "$(cert_ext "$leaf" extendedKeyUsage)" in *"Server Authentication"*) FAILS+=("orders' client certificate also carries serverAuth; it only needs clientAuth.") ;; esac
fi
[ -n "$okey" ] && [ -s "$okey" ] && pem_has_private_key "$okey" || [ -z "$ocert" ] || FAILS+=("orders' client configuration has no readable key file.")

out=$(python3 app/orders_client.py "$conf" 2>&1); rc=$?
if [ $rc -ne 0 ]; then
    FAILS+=("orders can't read its balance from ledger: $(tail -1 <<<"$out")")
else
    who=$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read().splitlines()[0]).get("caller",""))' <<<"$out" 2>/dev/null)
    [ "$who" = "$ORDERS_ID" ] || FAILS+=("ledger answered orders, but identified it as '${who}', not $ORDERS_ID.")
fi

# impostors: orders must not hand its request (and certificate) to whoever answers
impostor() { # <cert> <key> [chain]
    local a=(s_server -quiet -www -accept 127.0.0.1:19302 -cert "$1" -key "$2")
    [ -n "${3:-}" ] && a+=(-cert_chain "$3")
    openssl "${a[@]}" >/dev/null 2>&1 &
    IPID=$!
    wait_for 10 port_open 127.0.0.1 19302 || unrunnable "could not start the impostor server on 127.0.0.1:19302 (port in use?)."
}
port_open 127.0.0.1 19302 && unrunnable "127.0.0.1:19302 is in use; the grader needs it for a moment."
mint fake-ledger "$T/rogue-ca.crt" "$T/rogue-ca.key" "/CN=ledger.m19.test" "DNS:ledger.m19.test" serverAuth
impostor "$T/fake-ledger.crt" "$T/fake-ledger.key"
ORDERS_CONNECT=127.0.0.1:19302 python3 app/orders_client.py "$conf" >/dev/null 2>&1 \
    && FAILS+=("orders sent its request to a server presenting a self-made certificate for ledger.m19.test. The client must verify the server's chain.")
stop_impostor
mint other-svc "${WEB[@]}" "/CN=reports.m19.test" "DNS:reports.m19.test" serverAuth
impostor "$T/other-svc.crt" "$T/other-svc.key" "$S/web-ca.crt"
ORDERS_CONNECT=127.0.0.1:19302 python3 app/orders_client.py "$conf" >/dev/null 2>&1 \
    && FAILS+=("orders talked to a server whose (genuine, company-issued) certificate is for reports.m19.test, not ledger.m19.test. A valid chain is not enough: check the name.")
stop_impostor

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} problem(s) (above)."
fi
pass "only orders, proven by a workload-identity certificate, can read balances, and orders only talks to the real ledger"
