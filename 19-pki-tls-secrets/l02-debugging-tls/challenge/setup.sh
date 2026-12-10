#!/usr/bin/env bash
# l02 setup: a small internal PKI (generated now, on your machine), certificates for six
# services, and the servers that present them on 127.0.0.1:19401-19406. Also writes the
# inventory-sync job's container build in work/client/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m19/pem.sh"
require_cmd openssl
require_cmd awk
cd "$DRILL_DIR"

if [ -d work ] || [ -d .state ]; then
    echo "work/ or .state/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
for p in 19401 19402 19403 19404 19405 19406; do
    port_open 127.0.0.1 "$p" && { echo "127.0.0.1:$p is already in use; free it and run again." >&2; exit 1; }
done

# date in openssl ca's format, N days from now (negative = past)
when() {
    date -u -d "$1 days" +%y%m%d%H%M%SZ 2>/dev/null || date -u -v"${1}d" +%y%m%d%H%M%SZ
}

umask 077
S=.state; CA=$S/ca
mkdir -p "$CA/new" work/pki work/endpoints work/client
: >"$CA/index.txt"; echo 1000 >"$CA/serial"

cat >"$CA/ca.cnf" <<'EOF'
[ca]
default_ca = issuing
[issuing]
dir = .state/ca
database = $dir/index.txt
serial = $dir/serial
new_certs_dir = $dir/new
certificate = work/pki/issuing-ca.crt
private_key = work/pki/issuing-ca.key
default_md = sha256
policy = anything
unique_subject = no
copy_extensions = none
[anything]
commonName = supplied
[root_dn]
O = Example Corp
CN = Example Corp Internal Root CA
[req]
distinguished_name = root_dn
prompt = no
x509_extensions = v3_root
[v3_root]
basicConstraints = critical, CA:true
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
[v3_issuing]
basicConstraints = critical, CA:true, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF

# Root (its key never leaves .state/) and the issuing CA
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out "$S/root.key" 2>/dev/null
openssl req -x509 -new -key "$S/root.key" -config "$CA/ca.cnf" -days 3650 -out work/pki/root.crt
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out work/pki/issuing-ca.key 2>/dev/null
openssl req -new -key work/pki/issuing-ca.key -subj '/O=Example Corp/CN=Example Corp Issuing CA 2' -out "$S/issuing.csr"
openssl x509 -req -in "$S/issuing.csr" -CA work/pki/root.crt -CAkey "$S/root.key" -CAcreateserial \
    -CAserial "$S/root.srl" -days 1825 -extfile "$CA/ca.cnf" -extensions v3_issuing -out work/pki/issuing-ca.crt 2>/dev/null
cp work/pki/root.crt "$S/root.crt"

# issue <service> <CN> <SAN> <start offset days> <end offset days> <key file>
issue() {
    local svc=$1 cn=$2 san=$3 from=$4 to=$5 key=$6 d=work/endpoints/$1
    mkdir -p "$d"
    [ -f "$key" ] || openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$key" 2>/dev/null
    openssl req -new -key "$key" -subj "/CN=$cn" -out "$S/$svc.csr"
    cat >"$S/$svc.ext" <<EOF
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = $san
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF
    openssl ca -batch -notext -config "$CA/ca.cnf" -in "$S/$svc.csr" -out "$S/$svc.crt" \
        -startdate "$(when "$from")" -enddate "$(when "$to")" -extfile "$S/$svc.ext" >/dev/null 2>&1 \
        || { echo "issuing the $svc certificate failed" >&2; exit 1; }
}

# billing: a good certificate, served without its intermediate
issue billing billing.m19.test "DNS:billing.m19.test" -10 80 work/endpoints/billing/tls.key
cp "$S/billing.crt" work/endpoints/billing/tls.crt

# search: the names on the certificate are not the name clients use
issue search search.m19.test "DNS:search-legacy.m19.test" -5 85 work/endpoints/search/tls.key
cat "$S/search.crt" work/pki/issuing-ca.crt >work/endpoints/search/tls.crt

# reports: issued on a build box whose clock ran two days fast
issue reports reports.m19.test "DNS:reports.m19.test" 2 92 work/endpoints/reports/tls.key
cat "$S/reports.crt" work/pki/issuing-ca.crt >work/endpoints/reports/tls.crt

# ledger: nobody renewed it
issue ledger ledger.m19.test "DNS:ledger.m19.test" -93 -3 work/endpoints/ledger/tls.key
cat "$S/ledger.crt" work/pki/issuing-ca.crt >work/endpoints/ledger/tls.crt

# inventory: the server is fine; the job that calls it isn't
issue inventory inventory.m19.test "DNS:inventory.m19.test" -1 89 work/endpoints/inventory/tls.key
cat "$S/inventory.crt" work/pki/issuing-ca.crt >work/endpoints/inventory/tls.crt

# payments: renewed last night with a new key; the deploy shipped the new certificate and
# kept the old key file
issue payments payments.m19.test "DNS:payments.m19.test" -1 89 "$S/payments-new.key"
cat "$S/payments.crt" work/pki/issuing-ca.crt >work/endpoints/payments/tls.crt
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out work/endpoints/payments/tls.key 2>/dev/null
rm -f "$S/payments-new.key"

cat >work/client/Dockerfile <<'EOF'
# inventory-sync: the nightly job that pulls stock levels from the inventory service.
FROM alpine:3.22
RUN apk add --no-cache curl ca-certificates
ENTRYPOINT ["curl", "-sS", "--fail", "https://inventory.m19.test:19405/"]
EOF

chmod 644 work/pki/*.crt work/endpoints/*/tls.crt work/client/*
echo
echo "Starting the endpoints:"
./serve.sh start || true
echo
echo "Six services on 127.0.0.1:19401-19406; files in work/. Read README.md."
