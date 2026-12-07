#!/usr/bin/env bash
# Builds the broken environment for i4-mtls-after-ca-rotation. Idempotent: issues a fresh
# private PKI every run and starts the API as it was before the rotation, with the newly
# issued client certificate handed to the caller.
#
#   certs/ledger.drill.test.{crt,key}  the API's server certificate
#   certs/client-ca.crt                the client CA the API trusts (unchanged since 2025)
#   clients/orders-svc.{crt,key}       orders-svc's client certificate, reissued by the
#                                      platform after the rotation (chain included)
#   clients/server-ca.crt              the CA callers use to verify the API
#   platform-ca/                       what the platform team published for the rotation
# Every CA private key is deleted: nobody here can issue a certificate.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
require_cmd openssl
cd "$DRILL_DIR"
docker compose down --remove-orphans >/dev/null 2>&1 || true
rm -rf certs clients platform-ca .drill pki
mkdir -p certs clients platform-ca .drill pki
cp nginx.conf.template nginx.conf

ca_ext='basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n'
cd pki
# Server side: one CA that signs the API's certificate.
openssl req -x509 -newkey rsa:2048 -nodes -keyout srv-ca.key -out srv-ca.crt -days 3650 \
    -subj "/O=Drill Platform/CN=Drill Internal Server CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout srv.key -out srv.csr -subj "/CN=ledger.drill.test" 2>/dev/null
printf 'subjectAltName=DNS:ledger.drill.test\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n' > srv.ext
openssl x509 -req -in srv.csr -CA srv-ca.crt -CAkey srv-ca.key -CAcreateserial -out srv.crt -days 365 -extfile srv.ext 2>/dev/null

# Client side, before the rotation: a single-tier CA that signed client certs directly.
openssl req -x509 -newkey rsa:2048 -nodes -keyout c25.key -out c25.crt -days 3650 \
    -subj "/O=Drill Platform/CN=Drill Client CA 2025" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null

# Client side, after the rotation: a three-tier hierarchy, offline root -> policy CA ->
# issuing CA, which is what the platform's new PKI looks like.
openssl req -x509 -newkey rsa:2048 -nodes -keyout c26root.key -out c26root.crt -days 3650 \
    -subj "/O=Drill Platform/CN=Drill Client Root CA 2026" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
printf "$ca_ext" > int.ext
openssl req -newkey rsa:2048 -nodes -keyout c26pol.key -out c26pol.csr \
    -subj "/O=Drill Platform/CN=Drill Client Policy CA 2026" 2>/dev/null
openssl x509 -req -in c26pol.csr -CA c26root.crt -CAkey c26root.key -CAcreateserial -out c26pol.crt -days 3000 -extfile int.ext 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout c26int.key -out c26int.csr \
    -subj "/O=Drill Platform/CN=Drill Client Issuing CA 2026 I1" 2>/dev/null
openssl x509 -req -in c26int.csr -CA c26pol.crt -CAkey c26pol.key -CAcreateserial -out c26int.crt -days 1825 -extfile int.ext 2>/dev/null

# orders-svc's new client certificate, issued by the new intermediate.
openssl req -newkey rsa:2048 -nodes -keyout orders.key -out orders.csr -subj "/O=Drill Platform/CN=orders-svc" 2>/dev/null
printf 'extendedKeyUsage=clientAuth\nkeyUsage=critical,digitalSignature\n' > cli.ext
openssl x509 -req -in orders.csr -CA c26int.crt -CAkey c26int.key -CAcreateserial -out orders.crt -days 30 -extfile cli.ext 2>/dev/null
cd ..

cp pki/srv.crt certs/ledger.drill.test.crt
cp pki/srv.key certs/ledger.drill.test.key
cp pki/c25.crt certs/client-ca.crt
cat pki/orders.crt pki/c26int.crt pki/c26pol.crt > clients/orders-svc.crt
cp pki/orders.key clients/orders-svc.key
cp pki/srv-ca.crt clients/server-ca.crt
cp pki/c26root.crt platform-ca/client-root-ca-2026.crt
cp pki/c26pol.crt  platform-ca/client-policy-ca-2026.crt
cp pki/c26int.crt  platform-ca/client-issuing-ca-2026-i1.crt
# verify.sh grades with private copies, so editing the files above cannot change the grade.
cp clients/orders-svc.crt .drill/client.crt
cp clients/orders-svc.key .drill/client.key
cp pki/srv-ca.crt .drill/server-ca.pem
chmod 644 certs/* clients/*.crt platform-ca/*
chmod 600 clients/orders-svc.key .drill/client.key
rm -rf pki

docker compose --progress quiet up -d --wait
echo
echo "ledger-api is serving ledger.drill.test on 127.0.0.1:9444. The report is in README.md."
