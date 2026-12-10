#!/usr/bin/env bash
# l03 setup: two separate PKIs generated now (web server certificates, and workload
# identities), ledger's and orders' configuration in work/, and ledger running on
# 127.0.0.1:19301.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m19/pem.sh"
require_cmd openssl
require_cmd python3
cd "$DRILL_DIR"
if [ -d work ] || [ -d .state ]; then
    echo "work/ or .state/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
port_open 127.0.0.1 19301 && { echo "127.0.0.1:19301 is already in use; free it and run again." >&2; exit 1; }

umask 077
S=.state
mkdir -p "$S" work/pki work/ledger work/orders
key() { openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:"${2:-P-256}" -out "$1" 2>/dev/null; }
# sign <csr> <ca crt> <ca key> <days> <out> <extensions...>
sign() {
    local csr=$1 cacrt=$2 cakey=$3 days=$4 out=$5; shift 5
    printf '%s\n' "$@" >"$S/ext.tmp"
    openssl x509 -req -in "$csr" -CA "$cacrt" -CAkey "$cakey" -set_serial "0x$(openssl rand -hex 12)" \
        -days "$days" -extfile "$S/ext.tmp" -out "$out" 2>/dev/null
    rm -f "$S/ext.tmp"
}
selfsign() { # <key> <subject> <days> <out> <pathlen or ''>
    local bc="critical,CA:true"; [ -n "$5" ] && bc="$bc,pathlen:$5"
    openssl req -x509 -new -key "$1" -subj "$2" -days "$3" -out "$4" \
        -addext "keyUsage=critical,keyCertSign,cRLSign" -addext "basicConstraints=$bc" 2>/dev/null \
    || openssl req -x509 -new -key "$1" -subj "$2" -days "$3" -out "$4"
}
CA_EXT=("basicConstraints=critical,CA:true,pathlen:0" "keyUsage=critical,keyCertSign,cRLSign" "subjectKeyIdentifier=hash" "authorityKeyIdentifier=keyid:always")

# 1. The web PKI: every server certificate in the company, and (last year) a few
#    certificates handed to services "for mTLS someday".
key "$S/web-root.key" P-384
selfsign "$S/web-root.key" "/O=Example Corp/CN=Example Corp Web Root CA" 3650 work/pki/web-root.crt ""
key "$S/web-ca.key"
openssl req -new -key "$S/web-ca.key" -subj "/O=Example Corp/CN=Example Corp Web Issuing CA" -out "$S/web-ca.csr"
sign "$S/web-ca.csr" work/pki/web-root.crt "$S/web-root.key" 1825 "$S/web-ca.crt" "${CA_EXT[@]}"
cp "$S/web-ca.crt" work/pki/web-ca.crt

key work/ledger/tls.key
openssl req -new -key work/ledger/tls.key -subj "/CN=ledger.m19.test" -out "$S/ledger.csr"
sign "$S/ledger.csr" "$S/web-ca.crt" "$S/web-ca.key" 90 "$S/ledger.crt" \
    "basicConstraints=critical,CA:false" "keyUsage=critical,digitalSignature" "extendedKeyUsage=serverAuth" \
    "subjectAltName=DNS:ledger.m19.test"
cat "$S/ledger.crt" "$S/web-ca.crt" >work/ledger/tls.crt

key work/orders/tls.key
openssl req -new -key work/orders/tls.key -subj "/CN=orders" -out "$S/orders.csr"
sign "$S/orders.csr" "$S/web-ca.crt" "$S/web-ca.key" 365 "$S/orders.crt" \
    "basicConstraints=critical,CA:false" "keyUsage=critical,digitalSignature" "extendedKeyUsage=serverAuth" \
    "subjectAltName=DNS:orders.m19.test"
cat "$S/orders.crt" "$S/web-ca.crt" >work/orders/tls.crt

# 2. The workload identity CA: issues short-lived client certificates whose identity is a
#    SPIFFE ID in the URI SAN. Its key is in work/pki/ because, in this lab, you are the
#    platform team that runs it.
key work/pki/workload-ca.key
selfsign work/pki/workload-ca.key "/O=Example Corp/CN=Example Corp Workload Identity CA" 1825 work/pki/workload-ca.crt 0
cp work/pki/workload-ca.crt work/pki/workload-ca.key "$S/"

cat >work/ledger.json <<'EOF'
{
  "listen": "127.0.0.1:19301",
  "cert": "work/ledger/tls.crt",
  "key": "work/ledger/tls.key",
  "client_auth": "optional",
  "client_ca": "work/pki/web-root.crt",
  "authorize": {
    "mode": "cn-prefix",
    "allow": ["orders"]
  }
}
EOF
cat >work/orders-client.json <<'EOF'
{
  "url": "https://ledger.m19.test:19301/balance",
  "connect_to": "127.0.0.1:19301",
  "service_name": "orders",
  "verify_server": false,
  "check_hostname": false,
  "ca": null,
  "cert": null,
  "key": null
}
EOF
chmod 644 work/pki/*.crt work/*/tls.crt work/*.json
echo
./serve.sh start
echo
echo "orders today:"
python3 app/orders_client.py work/orders-client.json || true
echo
echo "ledger is on 127.0.0.1:19301; configuration and certificates in work/. Read README.md."
