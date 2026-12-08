#!/usr/bin/env bash
# l13 verify: copies only work/assets/tls into an empty directory, runs your binary
# there, and checks pages and static files still work.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
NB_SCHEME=https
[ -f "$NB_WORK/assets/tls/cert.pem" ] && [ -f "$NB_WORK/assets/tls/key.pem" ] \
    || unrunnable "expected work/assets/tls/cert.pem and key.pem. Run ./setup.sh."
nb_build
NB_RUN_DIR="$NB_TMP/run"; mkdir -p "$NB_RUN_DIR/assets"
cp -R "$NB_WORK/assets/tls" "$NB_RUN_DIR/assets/"
nb_start -dsn="$(nb_dsn)"

nb_req GET /; expect_status 200 "GET / from a directory with no templates on disk"
grep -q '<html' "$NB_BODY" || fail "GET / did not render HTML."
nb_req GET /static/css/main.css; expect_status 200 "GET /static/css/main.css with no static files on disk"
nb_header Content-Type | grep -qi text/css || fail "main.css is not served as text/css."
cmp -s "$NB_BODY" "$NB_WORK/assets/static/css/main.css" 2>/dev/null \
    || [ ! -f "$NB_WORK/assets/static/css/main.css" ] || fail "the served main.css differs from work/assets/static/css/main.css."
nb_req GET /user/login; expect_status 200 "GET /user/login"
nb_req GET /static/no-such-file.css; expect_status 404 "GET a static file that does not exist"
grep -aqE -- '-----BEGIN (EC |RSA )?PRIVATE KEY-----' "$NB_TMP/web" && fail "the binary contains a private key: TLS material must stay out of the embed."
pass "templates and static files are served from the binary."
