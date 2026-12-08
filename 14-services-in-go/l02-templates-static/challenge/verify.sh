#!/usr/bin/env bash
# l02 verify: builds and runs the app on :4000, then checks the rendered home page and
# the static file server.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

NB_ADDR_FLAG=0 NB_PORT=4000
require_notebin
nb_build
nb_start

nb_req GET /; expect_status 200 "GET /"
nb_header Content-Type | grep -qi 'text/html' || fail "GET / is not served as text/html."
for tag in '<html' '<title>' '<nav' '</html>'; do
    nb_body_has "$tag" || fail "GET / has no $tag - is the layout rendered with the nav partial?"
done
nb_body_has '\{\{' && fail "GET / contains a raw '{{': a template action was not executed."
nb_body_has '/static/css/main.css' || fail "the page does not link the stylesheet /static/css/main.css."
nb_req GET /static/css/main.css; expect_status 200 "GET /static/css/main.css"
nb_header Content-Type | grep -qi 'text/css' || fail "main.css is not served as text/css."
nb_req GET /static/css/no-such-file.css; expect_status 404 "GET a static file that does not exist"
nb_req GET '/static/../go.mod' --path-as-is
[ "$NB_STATUS" = 200 ] && grep -q '^module ' "$NB_BODY" && fail "/static/../go.mod served your go.mod: path traversal."
nb_req GET '/static/..%2fgo.mod'
[ "$NB_STATUS" = 200 ] && grep -q '^module ' "$NB_BODY" && fail "/static/..%2fgo.mod served your go.mod: path traversal."
pass "the HTML layout renders and the static file server works."
