#!/usr/bin/env bash
# Builds the broken environment for k1-lb-redirect-loop-client-ip. Idempotent: issues a
# fresh certificate for the load balancer, resets the LB and app config to the state
# they were in after the TLS move, and starts everything.
#
#   lb/nginx.conf     the load balancer config (edit this)
#   app/app.conf      login-web's settings (edit this)
#   certs/            the LB's certificate and key
#   trust/drill-ca.crt the CA users' machines trust
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
require_cmd openssl
cd "$DRILL_DIR"
docker compose down --remove-orphans >/dev/null 2>&1 || true
rm -rf certs trust pki
mkdir -p certs trust pki
cp lb/nginx.conf.template lb/nginx.conf
cp app/app.conf.template app/app.conf

cd pki
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 3650 \
    -subj "/O=Drill Platform/CN=Drill Edge CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout lb.key -out lb.csr -subj "/CN=login.drill.test" 2>/dev/null
printf 'subjectAltName=DNS:login.drill.test\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n' > lb.ext
openssl x509 -req -in lb.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out lb.crt -days 90 -extfile lb.ext 2>/dev/null
cd ..
cp pki/lb.crt certs/login.drill.test.crt
cp pki/lb.key certs/login.drill.test.key
cp pki/ca.crt trust/drill-ca.crt
chmod 644 certs/* trust/*
rm -rf pki

docker compose --progress quiet up -d --wait
echo
echo "login.drill.test is behind the load balancer on 127.0.0.1:9445. The report is in README.md."
