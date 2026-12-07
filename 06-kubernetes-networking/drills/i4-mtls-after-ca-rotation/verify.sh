#!/usr/bin/env bash
# Objective pass/fail for i4-mtls-after-ca-rotation. No self-grading.
#
# Asserts the SYMPTOM is gone without giving up what mTLS is for:
#   1. orders-svc, presenting the certificate the platform issued it, gets 200;
#   2. a caller presenting no certificate is refused;
#   3. a caller presenting a certificate from a CA minted on the spot by an
#      "attacker", with the same subject as orders-svc, is refused.
# So turning client verification off, or making it optional, fails here.
# The client certificate and server CA are private copies taken at setup.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
require_cmd openssl
require_cmd curl
cd "$DRILL_DIR"
[ -f .drill/client.crt ] || unrunnable "run ./setup.sh first."

dc_running api || fail "nginx is not running - read 'docker compose logs api' for why."
wait_for 10 check_port 127.0.0.1 9444 || fail "nothing is listening on 127.0.0.1:9444 - check 'docker compose logs api'."

URL=https://ledger.drill.test:9444/
call() {   # call [curl cert args...] -> prints the HTTP status, or 000 if the handshake failed
    curl -s -o /dev/null -w '%{http_code}' --max-time 5 --cacert .drill/server-ca.pem \
         --resolve ledger.drill.test:9444:127.0.0.1 "$@" "$URL" 2>/dev/null || true
}

code=$(call --cert .drill/client.crt --key .drill/client.key)
[ "$code" = 200 ] || fail "orders-svc presenting its newly issued client certificate got '$code', not 200. The callers are still broken."
info "orders-svc with its new certificate: 200"

code=$(call)
[ "$code" = 200 ] && fail "a caller presenting NO client certificate got 200. The API must still require one."
info "no client certificate: refused ($code)"

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/evil-ca.key" -out "$tmp/evil-ca.crt" -days 1 \
    -subj "/O=Drill Platform/CN=Drill Client Issuing CA 2026 I1" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$tmp/evil.key" -out "$tmp/evil.csr" -subj "/O=Drill Platform/CN=orders-svc" 2>/dev/null
printf 'extendedKeyUsage=clientAuth\nkeyUsage=critical,digitalSignature\n' > "$tmp/cli.ext"
openssl x509 -req -in "$tmp/evil.csr" -CA "$tmp/evil-ca.crt" -CAkey "$tmp/evil-ca.key" -CAcreateserial \
    -out "$tmp/evil.crt" -days 1 -extfile "$tmp/cli.ext" 2>/dev/null
cat "$tmp/evil.crt" "$tmp/evil-ca.crt" > "$tmp/evil-chain.crt"
[ -s "$tmp/evil-chain.crt" ] || unrunnable "could not mint the attacker certificate with openssl."

code=$(call --cert "$tmp/evil-chain.crt" --key "$tmp/evil.key")
[ "$code" = 200 ] && fail "a certificate for CN=orders-svc from a CA nobody trusts got 200. Anyone can mint one of those."
info "forged orders-svc certificate from an untrusted CA: refused ($code)"

pass "orders-svc gets through with its new certificate, and callers without a trusted one are still refused."
