#!/usr/bin/env bash
# Builds the f02 starting state in work/: a small private PKI and an nginx TLS endpoint
# on 127.0.0.1:18443, run with docker compose. The endpoint is deliberately broken.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd openssl
require_compose

W="$DRILL_DIR/work"
if [ -d "$W" ]; then
    echo "work/ already exists. Run ./teardown.sh first for a fresh start." >&2
    exit 1
fi
mkdir -p "$W/pki" "$W/tls" "$W/nginx"
cd "$W/pki"
umask 077

echo "creating a root CA, an intermediate CA and a server certificate ..."
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -keyout root.key -out root.crt -subj "/O=Example Course/CN=Example Course Root CA" \
    -addext "basicConstraints=critical,CA:true" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null

cat > int.ext <<'X'
basicConstraints = critical, CA:true, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
X
openssl req -new -newkey rsa:2048 -nodes -keyout int.key -out int.csr \
    -subj "/O=Example Course/CN=Example Course Issuing CA 1" 2>/dev/null
openssl x509 -req -in int.csr -CA root.crt -CAkey root.key -CAcreateserial \
    -sha256 -days 1825 -extfile int.ext -out int.crt 2>/dev/null

cat > server.ext <<'X'
basicConstraints = CA:false
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:api-internal.example.test
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
X
openssl req -new -newkey rsa:2048 -nodes -keyout server.key -out server.csr \
    -subj "/O=Example Course/CN=api.example.test" 2>/dev/null
openssl x509 -req -in server.csr -CA int.crt -CAkey int.key -CAcreateserial \
    -sha256 -days 1 -extfile server.ext -out server.crt 2>/dev/null

cp server.crt server.key "$W/tls/"
chmod 0644 "$W/tls/server.crt" root.crt int.crt server.crt
openssl x509 -in root.crt -noout -fingerprint -sha256 > "$W/.root-fingerprint"
umask 022

cat > "$W/nginx/default.conf" <<'X'
server {
    listen 8443 ssl;
    server_name api.example.test;

    ssl_certificate     /etc/nginx/tls/server.crt;
    ssl_certificate_key /etc/nginx/tls/server.key;
    ssl_protocols       TLSv1.2 TLSv1.3;

    location = /health {
        default_type text/plain;
        return 200 "ok\n";
    }
    location / {
        return 404;
    }
}
X

cat > "$W/compose.yaml" <<'X'
name: f02-tls
services:
  api:
    image: nginx:1.27-alpine
    ports:
      - "127.0.0.1:18443:443"
    volumes:
      - ./nginx/default.conf:/etc/nginx/conf.d/default.conf:ro
      - ./tls:/etc/nginx/tls:ro
X

echo "starting the api service ..."
( cd "$W" && docker compose up -d --quiet-pull ) >/dev/null
echo
echo "Ready. Read README.md for the ticket. Your files are in work/."
