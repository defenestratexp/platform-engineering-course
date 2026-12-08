#!/usr/bin/env bash
# l08 verify: the create form, server-side validation with 422 and re-rendering,
# 400 for a body that can't be parsed, and Post/Redirect/Get. Rows it creates are
# deleted afterwards.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
nb_build
nb_start -dsn="$(nb_dsn)"

nb_req GET /note/create; expect_status 200 "GET /note/create"
grep -q '<form' "$NB_BODY" || fail "GET /note/create has no <form>."
for f in title body expires; do
    grep -qE "name=['\"]$f['\"]" "$NB_BODY" || fail "the create form has no '$f' field."
done

nb_req POST /note/create -H 'Content-Type: application/x-www-form-urlencoded' --data-binary 'title=%zz'
expect_status 400 "POST a body with broken percent-encoding"

nb_post /note/create "title=" "body=" "expires=7"
expect_status 422 "POST with an empty title and body"
grep -q '<form' "$NB_BODY" || fail "the 422 response does not show the form again."

long=$(printf 'x%.0s' $(seq 1 101))
nb_post /note/create "title=$long" "body=$NB_MARK-kept" "expires=7"
expect_status 422 "POST with a 101-character title"
grep -q "$NB_MARK-kept" "$NB_BODY" || fail "after a validation error, the body the user typed was not put back in the form."

emoji=$(printf '\xf0\x9f\x93\x8c%.0s' $(seq 1 30))   # 30 characters, 120 bytes
nb_post /note/create "title=$emoji $NB_MARK" "body=x" "expires=7"
[ "$NB_STATUS" = 422 ] && fail "a title under 100 characters but over 100 bytes was rejected: count characters, not bytes."
expect_redirect 303 '/note/view/[0-9]+$' "POST with a title under 100 characters but over 100 bytes"
nb_created_id >/dev/null

nb_post /note/create "title=$NB_MARK" "body=x" "expires=3"
expect_status 422 "POST with expires=3"
nb_post /note/create "title=$NB_MARK" "body=x" "expires=seven"
expect_status 422 "POST with expires=seven"

nb_create_note
expect_redirect 303 '/note/view/[0-9]+$' "POST a valid note"
id=$(nb_created_id)
d=$(nb_sql "SELECT DATEDIFF(expires, created) FROM notes WHERE id=$id")
[ "$d" = 7 ] || fail "expires=7 stored an expiry $d days after created."
nb_req GET "/note/view/$id"; expect_status 200 "GET the note just created"
grep -q "$NB_MARK body" "$NB_BODY" || fail "the new note's body is not on its page."
pass "the create form validates, shows problems with the input kept, and redirects on success."
