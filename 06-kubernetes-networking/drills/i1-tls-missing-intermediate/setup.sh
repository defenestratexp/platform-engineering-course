#!/usr/bin/env bash
# Builds the broken environment for i1-tls-missing-intermediate. Idempotent: issues a
# fresh private PKI (root -> intermediate -> leaf) and restarts the server with the
# renewed certificate as it was installed.
#
#   certs/api.drill.test.crt   the renewed certificate, as installed
#   certs/api.drill.test.key   its key
#   certs/ca-bundle.crt        what the CA sent alongside the certificate
#   trust/drill-root-ca.crt    the root every client trusts (stands in for the OS store)
# The CA keys are deleted: nobody here can issue a new certificate.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
require_cmd openssl
cd "$DRILL_DIR"
docker compose down --remove-orphans >/dev/null 2>&1 || true
rm -rf certs trust .drill pki; mkdir -p certs trust .drill pki
cp nginx.conf.template nginx.conf

cd pki
openssl req -x509 -newkey rsa:2048 -nodes -keyout root.key -out root.crt -days 3650 \
    -subj "/O=Drill Trust Services/CN=Drill Root CA R1" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout int.key -out int.csr \
    -subj "/O=Drill Trust Services/CN=Drill Issuing CA I3" 2>/dev/null
printf 'basicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\n' > int.ext
openssl x509 -req -in int.csr -CA root.crt -CAkey root.key -CAcreateserial -out int.crt -days 1825 -extfile int.ext 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout leaf.key -out leaf.csr -subj "/CN=api.drill.test" 2>/dev/null
printf 'subjectAltName=DNS:api.drill.test\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n' > leaf.ext
openssl x509 -req -in leaf.csr -CA int.crt -CAkey int.key -CAcreateserial -out leaf.crt -days 90 -extfile leaf.ext 2>/dev/null
cd ..
cp pki/leaf.crt certs/api.drill.test.crt
cp pki/leaf.key certs/api.drill.test.key
cp pki/int.crt  certs/ca-bundle.crt
cp pki/root.crt trust/drill-root-ca.crt
cp pki/root.crt .drill/root.pem          # verify.sh trusts only this copy
chmod 644 certs/*
rm -rf pki

docker compose --progress quiet up -d --wait
echo
echo "api.drill.test is serving the renewed certificate on 127.0.0.1:9443. The report is in README.md."
