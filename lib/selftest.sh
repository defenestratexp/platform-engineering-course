#!/usr/bin/env bash
# Self-test for drill.sh.
#
# WHY THIS EXISTS: every verify.sh in the repo is built on these helpers. An
# assertion that silently always returns 0 would make all 31 drills pass while
# teaching nothing, and nothing else in the repo would catch it. So each check
# is exercised in BOTH directions - it must succeed when it should and fail
# when it should.
set -uo pipefail
. "$(dirname "$0")/drill.sh"

T=0; F=0
ok()   { T=$((T+1)); printf '  ok    %s\n' "$1"; }
notok(){ F=$((F+1)); printf '  NOT OK  %s\n' "$1" >&2; }
expect_true()  { if "${@:2}"; then ok "$1"; else notok "$1 (expected success)"; fi; }
expect_false() { if "${@:2}"; then notok "$1 (expected failure)"; else ok "$1"; fi; }

echo "drill.sh selftest (lib version ${DRILL_LIB_VERSION})"
echo

echo "exit-code contract"
( pass "x" ) >/dev/null 2>&1; [ $? -eq 0 ] && ok "pass() exits 0" || notok "pass() must exit 0"
( fail "x" ) >/dev/null 2>&1; [ $? -eq 1 ] && ok "fail() exits 1" || notok "fail() must exit 1"
( unrunnable "x" ) >/dev/null 2>&1; [ $? -eq 2 ] && ok "unrunnable() exits 2" || notok "unrunnable() must exit 2"
echo

echo "check_resolves"
expect_true  "resolves localhost"            check_resolves localhost
expect_false "does not resolve a bogus name" check_resolves no-such-host.invalid
echo

echo "check_file_contains"
tmp=$(mktemp); printf 'alpha\nbeta\n' > "$tmp"
expect_true  "finds a line that is present" check_file_contains "$tmp" '^beta$'
expect_false "rejects a line that is absent" check_file_contains "$tmp" '^gamma$'
expect_false "rejects a missing file"        check_file_contains "/nonexistent/$$" 'x'
rm -f "$tmp"
echo

echo "check_port / check_http  (against a throwaway local server)"
port=$(python3 - <<'P'
import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()
P
)
srvdir=$(mktemp -d); echo hi > "$srvdir/index.html"
( cd "$srvdir" && python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 ) &
srv=$!
wait_for 10 check_port 127.0.0.1 "$port" || notok "could not start the test server"
expect_true  "detects an open port"             check_port 127.0.0.1 "$port"
expect_false "detects a closed port"            check_port 127.0.0.1 1
expect_true  "http 200 on a served path"        check_http "http://127.0.0.1:$port/" 200
expect_false "http 200 expected, 404 returned"  check_http "http://127.0.0.1:$port/nope" 200
expect_true  "http 404 when 404 is expected"    check_http "http://127.0.0.1:$port/nope" 404
kill $srv 2>/dev/null; wait $srv 2>/dev/null; rm -rf "$srvdir"
echo

echo "wait_for"
expect_true  "returns 0 when the command succeeds" wait_for 3 true
expect_false "returns 1 on timeout"                wait_for 2 false
echo

echo "assertions exit 1 on failure"
( assert_resolves no-such-host.invalid ) >/dev/null 2>&1
[ $? -eq 1 ] && ok "assert_resolves fails closed" || notok "assert_resolves must exit 1"
( assert_port 127.0.0.1 1 ) >/dev/null 2>&1
[ $? -eq 1 ] && ok "assert_port fails closed" || notok "assert_port must exit 1"
echo

echo "----------------------------------------"
if [ $F -eq 0 ]; then
    printf '%sALL %d CHECKS PASSED%s\n' "$_C_GRN" "$T" "$_C_OFF"; exit 0
else
    printf '%s%d of %d FAILED%s\n' "$_C_RED" "$F" "$((T+F))" "$_C_OFF" >&2; exit 1
fi
