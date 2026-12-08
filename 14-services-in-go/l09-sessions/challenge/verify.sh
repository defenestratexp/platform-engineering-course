#!/usr/bin/env bash
# l09 verify: sessions stored in MySQL and a one-time flash message. Creates a note,
# RESTARTS the app, then follows the redirect with the same cookie: the flash must
# survive the restart, then disappear on reload.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
n=$(nb_sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='notebin' AND TABLE_NAME='sessions'")
[ "$n" = 1 ] || fail "there is no sessions table in notebin."
nb_build
nb_start -dsn="$(nb_dsn)"

nb_req GET /note/create; expect_status 200 "GET /note/create"
nb_create_note "$(nb_csrf)"
expect_redirect 303 '/note/view/[0-9]+$' "POST a valid note"
loc=$(nb_header Location); nb_created_id >/dev/null
grep -qi '^set-cookie:' "$NB_HEADERS" || fail "the create response sets no session cookie."
grep -i '^set-cookie:' "$NB_HEADERS" | grep -qi httponly || fail "the session cookie is not HttpOnly."
rows=$(nb_sql "SELECT COUNT(*) FROM sessions WHERE expiry > UTC_TIMESTAMP()")
[ "${rows:-0}" -ge 1 ] || fail "no live row in the sessions table after the create: where is the session stored?"

nb_stop
nb_start -dsn="$(nb_dsn)"                  # same cookie jar, fresh process
nb_req GET "$loc"; expect_status 200 "GET $loc after a restart"
grep -q 'Note saved\.' "$NB_BODY" \
    || fail "no 'Note saved.' flash after the restart: is the session stored in MySQL, and found by the cookie?"
nb_req GET "$loc"
grep -q 'Note saved\.' "$NB_BODY" && fail "the flash message shows again on reload."
rm -f "$NB_JAR"
nb_req GET /static/css/main.css
grep -qi '^set-cookie:' "$NB_HEADERS" && fail "a static file set a session cookie: the session middleware runs on /static/."
pass "sessions live in MySQL and the flash message is shown exactly once."
