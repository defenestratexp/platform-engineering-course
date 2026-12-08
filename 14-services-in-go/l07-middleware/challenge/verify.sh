#!/usr/bin/env bash
# l07 verify: security headers on every response and one log line per request.
# (Panic recovery is checked by hand; see the README.)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
nb_build
nb_start -dsn="$(nb_dsn)"

check_headers() {
    local what=$1
    nb_header Content-Security-Policy | grep -q "default-src 'self'" || fail "$what: no Content-Security-Policy with default-src 'self'."
    [ "$(nb_header Referrer-Policy)" = strict-origin-when-cross-origin ] || fail "$what: Referrer-Policy is '$(nb_header Referrer-Policy)'."
    [ "$(nb_header X-Content-Type-Options)" = nosniff ] || fail "$what: X-Content-Type-Options is not nosniff."
    nb_header X-Frame-Options | grep -qi '^deny$' || fail "$what: X-Frame-Options is not deny."
    [ "$(nb_header X-XSS-Protection)" = 0 ] || fail "$what: X-XSS-Protection is not 0."
}
nb_req GET /;                       expect_status 200 "GET /";         check_headers "GET /"
nb_req GET "/no-such-page-$$";      expect_status 404 "GET unknown";   check_headers "a 404 response"
nb_req GET /static/css/main.css;    expect_status 200 "GET static";    check_headers "a static file"
nb_req DELETE /;                    expect_status 405 "DELETE /";      check_headers "a 405 response"

sleep 0.5
nb_log | grep -iE 'level=INFO|"level":"INFO"' | grep 'GET' | grep -q "/no-such-page-$$" \
    || fail "no INFO log line with the method and URI for GET /no-such-page-$$."
n=$(nb_log | grep -c "/no-such-page-$$")
[ "$n" -eq 1 ] || fail "GET /no-such-page-$$ was logged $n times; log each request once."
pass "security headers are on every response, and every request is logged once."
