#!/usr/bin/env bash
# Grades f02 from the outside, as a client would: a TLS connection to
# api.example.test:18443 (pinned to 127.0.0.1) that trusts ONLY the course root CA must
# succeed, /health must answer 200 "ok", and the served certificate must not expire within
# 30 days. How you get there is up to you.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd openssl
require_cmd curl
require_docker

W="$DRILL_DIR/work"
HOST=api.example.test PORT=18443
[ -f "$W/.root-fingerprint" ] && [ -f "$W/pki/root.crt" ] || unrunnable "work/ is missing or incomplete. Run ./setup.sh."

[ "$(openssl x509 -in "$W/pki/root.crt" -noout -fingerprint -sha256 2>/dev/null)" = "$(cat "$W/.root-fingerprint")" ] \
    || fail "work/pki/root.crt is not the root CA setup.sh created. Clients trust that root and only that root; you can't replace it."

info "TCP: is anything accepting connections on 127.0.0.1:$PORT?"
assert_port 127.0.0.1 "$PORT" "Is the api service running? (docker compose ps, in work/)"

info "TLS + HTTP: https://$HOST:$PORT/health, trusting only the course root"
errf=$(mktemp)
body=$(curl -sS --max-time 5 --cacert "$W/pki/root.crt" --resolve "$HOST:$PORT:127.0.0.1" \
    -w '\n%{http_code}' "https://$HOST:$PORT/health" 2>"$errf")
rc=$?
err=$(head -n 1 "$errf" 2>/dev/null); rm -f "$errf"
[ $rc -eq 0 ] || fail "a client can't complete the request. curl exit $rc: ${err:-no message}"
code=${body##*$'\n'}; text=$(printf '%s' "${body%$'\n'*}" | tr -d '[:space:]')
[ "$code" = 200 ] || fail "GET /health returned HTTP $code, expected 200."
[ "$text" = ok ] || fail "GET /health returned '$text', expected 'ok'."

info "certificate lifetime"
leaf=$(openssl s_client -connect "127.0.0.1:$PORT" -servername "$HOST" </dev/null 2>/dev/null \
    | openssl x509 2>/dev/null) || fail "could not read the served certificate with openssl s_client."
printf '%s\n' "$leaf" | openssl x509 -noout -checkend $((30 * 86400)) >/dev/null 2>&1 \
    || fail "the served certificate expires within 30 days ($(printf '%s\n' "$leaf" | openssl x509 -noout -enddate)). Monitoring will page again."

pass "clients can reach https://$HOST:$PORT/health with a valid, trusted, long-lived certificate."
