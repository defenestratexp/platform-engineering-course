#!/usr/bin/env bash
# l11 verify: signup, bcrypt, login with a new session token, CSRF tokens, protected
# routes and logout. Signs up a throwaway user (deleted afterwards).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
n=$(nb_sql "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='notebin' AND TABLE_NAME='users'")
[ "$n" = 1 ] || fail "there is no users table in notebin."
NB_SCHEME=https
nb_build
nb_start -dsn="$(nb_dsn)"
email="$NB_MARK@example.com" pw="correct-horse-$$"

nb_req GET /note/create;  expect_redirect 303 '/user/login' "anonymous GET /note/create"
nb_post /note/create "title=x" "body=x" "expires=7"
[ "$NB_STATUS" = 303 ] || [ "$NB_STATUS" = 400 ] || fail "anonymous POST /note/create returned $NB_STATUS; expected a redirect to login (or a CSRF 400)."
[ "$NB_STATUS" = 303 ] && { nb_header Location | grep -q /user/login || fail "anonymous POST /note/create was not sent to login."; }

nb_req GET /user/signup; expect_status 200 "GET /user/signup"
tok=$(nb_csrf); [ -n "$tok" ] || fail "the signup form has no hidden csrf_token field."
nb_post /user/signup "name=Verify" "email=$email" "password=$pw"
expect_status 400 "signup POST with no CSRF token"
nb_post /user/signup "csrf_token=not-$tok" "name=Verify" "email=$email" "password=$pw"
expect_status 400 "signup POST with a wrong CSRF token"
nb_post /user/signup "csrf_token=$tok" "name=Verify" "email=$email" "password=short"
expect_status 422 "signup with a 5-character password"
nb_req GET /user/signup
nb_post /user/signup "csrf_token=$(nb_csrf)" "name=Verify" "email=not-an-email" "password=$pw"
expect_status 422 "signup with an invalid email"
nb_req GET /user/signup
nb_post /user/signup "csrf_token=$(nb_csrf)" "name=" "email=$email" "password=$pw"
expect_status 422 "signup with no name"
nb_req GET /user/signup
nb_post /user/signup "csrf_token=$(nb_csrf)" "name=Verify" "email=$email" "password=$pw"
expect_redirect 303 '/user/login' "signup with valid details"

hash=$(nb_sql "SELECT hashed_password FROM users WHERE email='$email'")
[ -n "$hash" ] || fail "no users row with a hashed_password for $email."
echo "$hash" | grep -qF -- "$pw" && fail "the password is stored in plain text."
cost=$(echo "$hash" | sed -nE 's/^\$2[aby]\$([0-9]{2})\$.*/\1/p')
[ -n "$cost" ] || fail "the stored hash is not a bcrypt hash."
[ "$((10#$cost))" -ge 12 ] || fail "bcrypt cost is $cost; use 12 or more."

nb_req GET /user/signup
nb_post /user/signup "csrf_token=$(nb_csrf)" "name=Verify" "email=$email" "password=$pw"
expect_status 422 "signup with an email that already has an account"

nb_req GET /user/login
nb_post /user/login "csrf_token=$(nb_csrf)" "email=$email" "password=wrong-password"
expect_status 422 "login with the wrong password"
cp "$NB_BODY" "$NB_TMP/wrong-pw"
nb_post /user/login "csrf_token=$(nb_csrf)" "email=nobody-$NB_MARK@example.com" "password=wrong-password"
expect_status 422 "login with an unknown email"
diff <(grep -viE 'csrf_token|value=' "$NB_TMP/wrong-pw") <(grep -viE 'csrf_token|value=' "$NB_BODY") >/dev/null \
    || fail "the login page says something different for an unknown email than for a wrong password: that tells an attacker which addresses have accounts."

cookies() { grep -vE '^# |^$' "$NB_JAR" | awk '{print $6"="$7}' | sort | tr '\n' ' '; }
nb_req GET /user/login
before=$(cookies)
nb_post /user/login "csrf_token=$(nb_csrf)" "email=$email" "password=$pw"
expect_status 303 "login with the right password"
after=$(cookies)
[ "$before" != "$after" ] || fail "no cookie changed at login: renew the session token when the user logs in (session fixation)."

nb_req GET /note/create; expect_status 200 "logged-in GET /note/create"
nb_header Cache-Control | grep -q no-store || fail "the protected page can be cached (no Cache-Control: no-store)."
nb_create_note "$(nb_csrf)"
expect_redirect 303 '/note/view/[0-9]+$' "logged-in POST /note/create"; nb_created_id >/dev/null

nb_req GET /
nb_post /user/logout "csrf_token=$(nb_csrf)"
expect_redirect 303 '/$' "POST /user/logout"
nb_req GET /note/create; expect_redirect 303 '/user/login' "GET /note/create after logout"
nb_req GET /user/logout; [ "$NB_STATUS" = 405 ] || [ "$NB_STATUS" = 404 ] || fail "GET /user/logout returned $NB_STATUS; logging out must need a POST."
pass "signup, bcrypt, login with a new session, CSRF tokens, protected routes and logout all hold."
