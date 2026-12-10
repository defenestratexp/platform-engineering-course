#!/usr/bin/env bash
# l02 verify: a real TLS client for each service. For every endpoint on 127.0.0.1:19401-19406
# it connects with the service's name as SNI, verifies the chain against the internal root
# setup created, checks the name and the validity window, and expects an HTTP 200. Then it
# builds the inventory-sync image from work/client/ and runs curl inside it, with the image's
# own trust store, against the inventory service.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m19/pem.sh"
require_cmd openssl
require_cmd curl
cd "$DRILL_DIR"
ROOT=.state/root.crt
[ -s "$ROOT" ] || fail "setup has not been run (.state/root.crt is missing). Run ./setup.sh."
SERVICES="billing:19401 search:19402 reports:19403 ledger:19404 inventory:19405 payments:19406"
MIN_DAYS_LEFT=14

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
FAILS=()

for s in $SERVICES; do
    name=${s%%:*}; port=${s##*:}; host="$name.m19.test"
    if ! port_open 127.0.0.1 "$port"; then
        FAILS+=("$name: nothing is listening on 127.0.0.1:$port (./serve.sh status, and .run/$name.log).")
        continue
    fi
    out=$(printf 'GET / HTTP/1.0\r\n\r\n' | timeout 10 openssl s_client -connect "127.0.0.1:$port" \
        -servername "$host" -verify_hostname "$host" -CAfile "$ROOT" -brief -ign_eof 2>&1)
    if ! grep -q 'Verification: OK' <<<"$out"; then
        why=$(grep -E 'Verify return code|verify error|Verification error' <<<"$out" | head -1)
        FAILS+=("$name: a client that trusts the internal root rejects https://$host:$port/ (${why:-handshake failed})")
        continue
    fi
    # what the server actually sends: the leaf must still have runway
    printf '' | timeout 10 openssl s_client -connect "127.0.0.1:$port" -servername "$host" -showcerts </dev/null 2>/dev/null \
        | awk '/-----BEGIN CERTIFICATE-----/{p=1} p{print} /-----END CERTIFICATE-----/{exit}' >"$T/$name.pem"
    if ! openssl x509 -in "$T/$name.pem" -noout -checkend $((MIN_DAYS_LEFT * 86400)) >/dev/null 2>&1; then
        FAILS+=("$name: the certificate it serves expires within $MIN_DAYS_LEFT days; that's tomorrow's incident.")
    fi
    code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --cacert "$ROOT" \
        --resolve "$host:$port:127.0.0.1" "https://$host:$port/" 2>"$T/curl.err") || true
    [ "$code" = 200 ] || FAILS+=("$name: curl https://$host:$port/ got ${code:-no response}: $(head -1 "$T/curl.err")")
done

# The inventory-sync job: its own image, its own trust store, no flags to help it.
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    unrunnable "docker is not available, so the inventory-sync image can't be checked (the other services: ${#FAILS[@]} problem(s))."
fi
IMG=m19-l02-inventory-sync:verify
if [ ! -f work/client/Dockerfile ]; then
    FAILS+=("inventory-sync: work/client/Dockerfile is missing.")
elif ! docker build -q -t "$IMG" work/client >"$T/build.log" 2>&1; then
    FAILS+=("inventory-sync: the image in work/client/ does not build: $(tail -2 "$T/build.log" | tr '\n' ' ')")
else
    if ! docker run --rm --network host --add-host inventory.m19.test:127.0.0.1 --entrypoint curl "$IMG" \
            -sS --fail --max-time 10 -o /dev/null https://inventory.m19.test:19405/ >"$T/run.log" 2>&1; then
        FAILS+=("inventory-sync: curl inside the image fails against https://inventory.m19.test:19405/: $(head -1 "$T/run.log")")
    fi
    n=$(docker run --rm --entrypoint sh "$IMG" -c \
        'f=${CURL_CA_BUNDLE:-${SSL_CERT_FILE:-/etc/ssl/certs/ca-certificates.crt}}; grep -c "BEGIN CERTIFICATE" "$f" 2>/dev/null || echo 0' 2>/dev/null)
    if [ "${n:-0}" -lt 50 ]; then
        FAILS+=("inventory-sync: the image's trust store now holds ${n:-0} certificate(s). The job also calls public APIs: add the internal root to the system store, don't replace the store.")
    fi
    docker image rm -f "$IMG" >/dev/null 2>&1 || true
fi

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} service(s) still broken (above)."
fi
pass "every service presents a valid chain for its name, and inventory-sync trusts the internal root"
