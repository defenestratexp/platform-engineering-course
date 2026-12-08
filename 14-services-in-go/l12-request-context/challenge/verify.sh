#!/usr/bin/env bash
# l12 verify: a logged-in user whose account is deleted is logged out on the very next
# request.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
require_db
NB_SCHEME=https
nb_build
nb_start -dsn="$(nb_dsn)"
email="$NB_MARK@example.com"

nb_signup_login "Verify" "$email" "correct-horse-$$"
nb_req GET /note/create; expect_status 200 "logged-in GET /note/create"
nb_req GET /; grep -qiE 'log ?out' "$NB_BODY" || fail "the nav of a logged-in user has no logout."
nb_sql "DELETE FROM users WHERE email='$email'"
nb_req GET /note/create
expect_redirect 303 '/user/login' "GET /note/create after the account was deleted from the database"
nb_req GET /; grep -qiE 'log ?out' "$NB_BODY" && fail "after the account was deleted, the nav still offers logout."
pass "a deleted account's session stops authenticating on the next request."
