#!/usr/bin/env bash
# l05 verify: start-up refuses a database it can't use; the notes model serves live
# notes, hides missing and expired ones, and POST inserts a row. Rows it creates are
# deleted afterwards.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
nb_build
timeout 5 "$NB_TMP/web" -help 2>&1 | grep -q -- '-dsn' || fail "'web -help' does not list a -dsn flag."

# A wrong password must stop start-up, not produce a server that answers 500.
PORT=${M14_DB_PORT:-33061}
( cd "$NB_WORK" && timeout 15 "$NB_TMP/web" -addr=":$NB_PORT" \
    -dsn="web:wrong-$$@tcp(127.0.0.1:$PORT)/notebin?parseTime=true" ) >"$NB_TMP/bad.log" 2>&1
rc=$?
[ $rc -eq 124 ] && fail "with a bad DSN the app kept running instead of exiting: is the pool ever checked at start-up?"
[ $rc -eq 0 ] && fail "with a bad DSN the app exited 0; it should exit non-zero."
grep -qiE 'level=ERROR|"level":"ERROR"' "$NB_TMP/bad.log" || fail "with a bad DSN the app exited without an ERROR log line saying why."

nb_start -dsn="$(nb_dsn)"
read -r id title < <(nb_sql "SELECT id, title FROM notes WHERE expires > UTC_TIMESTAMP() ORDER BY id DESC LIMIT 1")
[ -n "${id:-}" ] || unrunnable "there are no live notes in the lab database. Run ./setup.sh."
nb_req GET "/note/view/$id"; expect_status 200 "GET /note/view/$id"
grep -qF -- "$title" "$NB_BODY" || fail "GET /note/view/$id does not show the note's title '$title'."
nb_req GET /note/view/2147483000; expect_status 404 "GET a note id that does not exist"

nb_sql "INSERT INTO notes (title, body, created, expires) VALUES ('$NB_MARK expired', 'x', DATE_SUB(UTC_TIMESTAMP(), INTERVAL 2 DAY), DATE_SUB(UTC_TIMESTAMP(), INTERVAL 1 DAY))"
eid=$(nb_sql "SELECT id FROM notes WHERE title='$NB_MARK expired'")
nb_req GET "/note/view/$eid"; expect_status 404 "GET an expired note"

nb_req POST /note/create
expect_redirect 303 '/note/view/[0-9]+$' "POST /note/create"
nid=$(nb_created_id)
[ "$(nb_sql "SELECT COUNT(*) FROM notes WHERE id=$nid")" = 1 ] \
    || fail "POST redirected to note $nid but there is no such row."
nb_req GET "/note/view/$nid"; expect_status 200 "GET the note POST just created"
pass "the pool is checked at start-up and the notes model behaves."
