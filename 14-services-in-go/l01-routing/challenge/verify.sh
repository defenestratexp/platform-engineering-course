#!/usr/bin/env bash
# l01 verify: builds work/cmd/web, runs it on :4000 and checks the routing contract
# over HTTP. Any implementation that behaves this way passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

NB_ADDR_FLAG=0 NB_PORT=4000
require_notebin
nb_build
nb_start

nb_req GET /;                 expect_status 200 "GET /"
nb_req GET /no-such-page;     expect_status 404 "GET /no-such-page (the home route must not catch every path)"
nb_req GET /note/view/42;     expect_status 200 "GET /note/view/42"
nb_body_has 42 || fail "GET /note/view/42: the body does not mention id 42."
for bad in abc 0 -1 1.5 '%2042'; do
    nb_req GET "/note/view/$bad"; expect_status 404 "GET /note/view/$bad"
done
nb_req GET /note/view/42/extra;  expect_status 404 "GET /note/view/42/extra"
nb_req GET /note/create;      expect_status 200 "GET /note/create"
nb_req POST /note/create;     expect_status 201 "POST /note/create"
nb_req DELETE /;              expect_status 405 "DELETE /"
nb_header Allow | grep -q GET || fail "DELETE / returned 405 but the Allow header does not list GET."
nb_req PUT /note/view/1;      expect_status 405 "PUT /note/view/1"
nb_req GET /note/create/;     [ "$NB_STATUS" = 200 ] && fail "GET /note/create/ (trailing slash) answered 200; only the exact path should."
nb_req HEAD /;                expect_status 200 "HEAD / (a GET route also answers HEAD)"
pass "routing contract holds: exact home route, validated id, method routing with 405 + Allow."
