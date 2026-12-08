#!/usr/bin/env bash
# l03 verify: the -addr flag, structured logs, and server errors that are logged but
# not leaked. Runs the app twice: once normally, once from an empty directory so the
# templates can't be found.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_notebin
nb_build
timeout 5 "$NB_TMP/web" -help 2>&1 | grep -q -- '-addr' || fail "'web -help' does not list an -addr flag."

nb_start                                   # with -addr=:$NB_PORT
nb_req GET /; expect_status 200 "GET / on the -addr port"
nb_log | grep -E "$NB_PORT" | grep -qiE 'level=INFO|"level":"INFO"' \
    || fail "no structured INFO log line mentioning the listen address :$NB_PORT."
nb_stop

# From an empty directory the templates can't load, so GET / must 500 cleanly.
NB_RUN_DIR="$NB_TMP/empty"; mkdir -p "$NB_RUN_DIR"
nb_start
nb_req GET /; expect_status 500 "GET / when the templates are missing"
grep -qiE 'no such file|open |\.html|\.tmpl|goroutine|assets/' "$NB_BODY" \
    && fail "the 500 response leaks internal detail to the client: $(head -c 200 "$NB_BODY")"
sleep 0.5
nb_log | grep -iE 'level=ERROR|"level":"ERROR"' | grep -q 'GET\|/' \
    || fail "no structured ERROR log line with the request method or URI for that 500."
pass "-addr works, logs are structured, and server errors are logged, not leaked."
