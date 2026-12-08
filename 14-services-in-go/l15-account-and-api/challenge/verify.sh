#!/usr/bin/env bash
# l15 verify: debug mode, the JSON note API, the account page, returning to the page
# you wanted after login, and changing your password. Signs up a throwaway user
# (deleted afterwards).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
require_cmd python3
NB_SCHEME=https
nb_build
timeout 5 "$NB_TMP/web" -help 2>&1 | grep -q -- '-debug' || fail "'web -help' does not list a -debug flag."
email="$NB_MARK@example.com" pw="correct-horse-$$" pw2="battery-staple-$$"

# Debug mode. To cause a real server error from outside, hide the notes table
# for a moment (renamed back on exit, whatever happens).
hide_notes() { nb_sql "RENAME TABLE notes TO notes_hidden_by_verify"; }
show_notes() { nb_sql "RENAME TABLE notes_hidden_by_verify TO notes" >/dev/null 2>&1; }
trap 'show_notes; nb_cleanup' EXIT

nb_start -dsn="$(nb_dsn)" -debug
hide_notes
nb_req GET /
show_notes
expect_status 500 "GET / with -debug while the notes table is missing"
grep -q "doesn't exist" "$NB_BODY" || fail "with -debug, the 500 response does not show the error."
grep -qE 'goroutine [0-9]+|\.go:[0-9]+' "$NB_BODY" || fail "with -debug, the 500 response has no stack trace."
nb_stop

nb_start -dsn="$(nb_dsn)"
hide_notes
nb_req GET /
show_notes
expect_status 500 "GET / without -debug while the notes table is missing"
grep -qE "doesn't exist|goroutine [0-9]+|\.go:[0-9]+" "$NB_BODY" && fail "without -debug, the 500 response leaks the error or a stack trace."

read -r id title < <(nb_sql "SELECT id, title FROM notes WHERE expires > UTC_TIMESTAMP() ORDER BY id LIMIT 1")
nb_req GET "/api/notes/$id"; expect_status 200 "GET /api/notes/$id"
nb_header Content-Type | grep -qi '^application/json' || fail "GET /api/notes/$id is not served as application/json."
grep -qi '^set-cookie:' "$NB_HEADERS" && fail "the API set a cookie; it needs no session."
python3 -I - "$NB_BODY" "$id" "$title" <<'PY' 2>"$NB_TMP/err" || fail "GET /api/notes/$id: $(cat "$NB_TMP/err")"
import json, sys, datetime
body, want_id, want_title = sys.argv[1], int(sys.argv[2]), sys.argv[3]
try:
    d = json.load(open(body))
except ValueError as e:
    sys.exit(f"the body is not JSON ({e})")
if not isinstance(d, dict): sys.exit("the body is not a JSON object")
for k in ("id", "title", "body", "created", "expires"):
    if k not in d: sys.exit(f"no '{k}' field")
if d["id"] != want_id: sys.exit(f"id is {d['id']!r}, want the number {want_id}")
if d["title"] != want_title: sys.exit(f"title is {d['title']!r}, want {want_title!r}")
for k in ("created", "expires"):
    try:
        datetime.datetime.fromisoformat(str(d[k]).replace("Z", "+00:00"))
    except ValueError:
        sys.exit(f"{k} is {d[k]!r}, not an RFC 3339 timestamp")
PY
for bad in 2147483000 abc; do
    nb_req GET "/api/notes/$bad"; expect_status 404 "GET /api/notes/$bad"
    nb_header Content-Type | grep -qi '^application/json' || fail "the 404 for /api/notes/$bad is not JSON."
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if isinstance(d,dict) and "error" in d else 1)' "$NB_BODY" 2>/dev/null \
        || fail "the 404 for /api/notes/$bad is not a JSON object with an \"error\" field."
done

nb_req GET /user/signup
nb_post /user/signup "csrf_token=$(nb_csrf)" "name=Verify Person" "email=$email" "password=$pw"
expect_redirect 303 '/user/login' "signup"

nb_req GET /account; expect_redirect 303 '/user/login' "anonymous GET /account"
nb_req GET /user/login
nb_post /user/login "csrf_token=$(nb_csrf)" "email=$email" "password=$pw"
expect_redirect 303 '^/account$' "login after being sent there from /account (should return to /account)"
nb_req GET /account; expect_status 200 "logged-in GET /account"
grep -qF "Verify Person" "$NB_BODY" && grep -qF "$email" "$NB_BODY" || fail "the account page does not show the name and email."
grep -q "$(date -u +%Y)" "$NB_BODY" || fail "the account page does not show when the account was created."
nb_header Cache-Control | grep -q no-store || fail "the account page can be cached (no Cache-Control: no-store)."

nb_req GET /account/password; expect_status 200 "GET /account/password"
tok=$(nb_csrf)
for f in current_password new_password confirm_password; do
    grep -qE "name=['\"]$f['\"]" "$NB_BODY" || fail "the change-password form has no '$f' field."
done
nb_post /account/password "csrf_token=$tok" "current_password=wrong-$$" "new_password=$pw2" "confirm_password=$pw2"
expect_status 422 "change password with the wrong current password"
nb_post /account/password "csrf_token=$tok" "current_password=$pw" "new_password=$pw2" "confirm_password=nope-$$"
expect_status 422 "change password with a confirmation that doesn't match"
nb_post /account/password "csrf_token=$tok" "current_password=$pw" "new_password=short" "confirm_password=short"
expect_status 422 "change password to a 5-character password"
nb_post /account/password "csrf_token=$tok" "current_password=$pw" "new_password=$pw2" "confirm_password=$pw2"
expect_redirect 303 '^/account$' "change password with valid input"

nb_req GET /
nb_post /user/logout "csrf_token=$(nb_csrf)"
nb_req GET /user/login
nb_post /user/login "csrf_token=$(nb_csrf)" "email=$email" "password=$pw"
expect_status 422 "login with the OLD password after changing it"
nb_post /user/login "csrf_token=$(nb_csrf)" "email=$email" "password=$pw2"
expect_status 303 "login with the NEW password"
nb_header Location | grep -qE '^(https?://[^/]*)?/' || fail "login redirected off-site: $(nb_header Location)"
pass "debug mode, the JSON API, account page, return-after-login and change-password all work."
