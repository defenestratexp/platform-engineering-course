#!/usr/bin/env bash
# l10 verify: HTTPS only, TLS 1.3 minimum, net/http's own errors in your structured
# log, a Secure session cookie, a slow client cut off, and the private key kept out
# of git.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
require_cmd openssl
require_cmd git
NB_SCHEME=https
[ -f "$NB_WORK/assets/tls/cert.pem" ] && [ -f "$NB_WORK/assets/tls/key.pem" ] \
    || fail "expected work/assets/tls/cert.pem and work/assets/tls/key.pem."

# Would git ever pick up the key? Check against the .gitignore files in work/.
G="$NB_TMP/gitcheck"; mkdir -p "$G"; cp -R "$NB_WORK/." "$G/"; rm -rf "$G/.git"
git -C "$G" init -q
git -C "$G" check-ignore -q assets/tls/key.pem \
    || fail "work/assets/tls/key.pem is not ignored by git: add it (or the directory) to work/.gitignore."

nb_build
nb_start -dsn="$(nb_dsn)"

nb_req GET /; expect_status 200 "GET / over HTTPS"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://localhost:$NB_PORT/")
[ "$code" = 400 ] || fail "plain HTTP to the port returned $code, expected 400 (is it still serving HTTP?)."
curl -sk -o /dev/null --max-time 5 --tls-max 1.2 "https://localhost:$NB_PORT/" \
    && fail "a TLS 1.2 client was accepted; the minimum should be TLS 1.3."
curl -sk -o /dev/null --max-time 5 --tlsv1.3 "https://localhost:$NB_PORT/" \
    || fail "a TLS 1.3 client was refused."
sleep 1
nb_log | grep -i 'TLS handshake error' | grep -qiE 'level=ERROR|"level":"ERROR"' \
    || fail "the TLS handshake error was not logged at ERROR in your structured format (http.Server.ErrorLog)."

nb_req GET /note/create
nb_create_note "$(nb_csrf)"; nb_created_id >/dev/null
grep -i '^set-cookie:' "$NB_HEADERS" | grep -qi 'secure' || fail "the session cookie is not Secure."

start=$SECONDS
# stdin stays open (the process substitution isn't waited on), so only the
# server can end this connection.
timeout 40 openssl s_client -connect "127.0.0.1:$NB_PORT" -quiet < <(sleep 30) >/dev/null 2>&1
took=$(( SECONDS - start ))
[ $took -le 12 ] || fail "a client that connected and sent nothing was kept for ${took}s; cut it off within 10s."
pass "HTTPS with TLS 1.3, structured server errors, Secure cookies, slow clients dropped after ${took}s."
