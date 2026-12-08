#!/usr/bin/env bash
# l06 verify: real data rendered through cached templates, escaped, with friendly
# dates and the current year on every page. Inserts one note with an HTML title (and
# deletes it afterwards).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
nb_build

nb_sql "INSERT INTO notes (title, body, created, expires) VALUES ('<script>alert(1)</script> $NB_MARK', 'is this escaped?', UTC_TIMESTAMP(), DATE_ADD(UTC_TIMESTAMP(), INTERVAL 1 DAY))"
xid=$(nb_sql "SELECT id FROM notes WHERE title LIKE '%$NB_MARK%'")

nb_start -dsn="$(nb_dsn)"
nb_req GET /; expect_status 200 "GET /"
nb_header Content-Type | grep -qi text/html || fail "GET / is not text/html."
while IFS= read -r t; do
    case "$t" in *[\<\>\&\'\"]*) continue ;; esac
    grep -qF -- "$t" "$NB_BODY" || fail "the home page does not list the recent note '$t'."
done < <(nb_sql "SELECT title FROM notes WHERE expires > UTC_TIMESTAMP() ORDER BY id DESC LIMIT 10")
grep -q "/note/view/$xid" "$NB_BODY" || fail "the home page does not link to /note/view/$xid."
grep -q "$(date -u +%Y)" "$NB_BODY" || fail "the home page does not show the current year."

nb_req GET "/note/view/$xid"; expect_status 200 "GET /note/view/$xid"
grep -q '<script>alert(1)</script>' "$NB_BODY" && fail "the note title was rendered as raw HTML: not escaped."
grep -q '&lt;script&gt;' "$NB_BODY" || fail "the escaped title is not on the view page."
grep -q 'is this escaped?' "$NB_BODY" || fail "the view page does not show the note's body."
grep -qE '[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)? \+0000 UTC' "$NB_BODY" \
    && fail "dates are printed in Go's default time.Time format, not a friendly one."
grep -q "$(date -u +%Y)" "$NB_BODY" || fail "the view page does not show the current year."
nb_req GET /note/view/2147483000; expect_status 404 "GET a note that does not exist"

# Templates are parsed at start-up: a broken one must stop the app, not a request.
nb_stop
T="$NB_TMP/broken"; mkdir -p "$T"; cp -R "$NB_WORK/." "$T/"
page=$(ls "$T"/assets/templates/pages/*.* 2>/dev/null | head -1)
if [ -n "$page" ]; then
    printf '\n{{ .ThisFieldDoesNotParse( }}\n' >>"$page"
    ( cd "$T" && timeout 10 "$NB_TMP/web" -addr=":$NB_PORT" -dsn="$(nb_dsn)" ) >/dev/null 2>&1
    rc=$?
    [ $rc -eq 124 ] && fail "with a template that doesn't parse, the app started anyway: parse the templates once at start-up."
    [ $rc -eq 0 ] && fail "with a template that doesn't parse, the app exited 0."
else
    info "no templates under work/assets/templates/pages/; skipping the broken-template check."
fi
pass "pages render real data, escaped, with friendly dates, from templates parsed at start-up."
