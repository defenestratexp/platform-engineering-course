#!/usr/bin/env bash
# Grades work/logsum.sh against the contract in README.md, from the outside:
# stdout, stderr line counts, exit codes, signal handling and speed. It never reads the
# script, so any implementation that keeps the contract passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_cmd awk
require_cmd mkfifo
require_cmd pgrep
require_cmd timeout

S="$DRILL_DIR/work/logsum.sh"
[ -e "$S" ] || fail "work/logsum.sh does not exist yet. Create it (see README.md)."
[ -x "$S" ] || fail "work/logsum.sh exists but is not executable. Running it directly gives 'Permission denied' (exit 126)."

T=$(mktemp -d)
cleanup() { exec 3>&- 2>/dev/null; chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
TD="$T/tmpdir"; mkdir "$TD"

# ---------------------------------------------------------------- fixtures --
A="$T/a.log"; B="$T/b.log"; E="$T/empty.log"
cat > "$A" <<'EOF'
# sample traffic
2026-03-01T10:00:00Z GET /api/users 200 120
2026-03-01T10:00:01Z POST /api/orders 201 340

this line is not a request
2026-03-01T10:00:02Z GET /health 200 3
2026-03-01T10:00:03Z GET /api/orders/7 404 15
2026-03-01T10:00:04Z GET /old 301 2
2026-03-01T10:00:05Z PUT /api/users/9 200 abc
2026-03-01T10:00:06Z GET /api/report 200 900
2026-03-01T10:00:07Z GET /api/stream 101 900
EOF
cat > "$B" <<'EOF'
2026-03-01T11:00:00Z GET /api/users 503 1500
2026-03-01T11:00:01Z GET /api/search 200 1500
2026-03-01T11:00:02Z GET /api/report 500 80
2026-03-01T11:00:03Z GET /x 99 1
2026-03-01T11:00:04Z GET /api/report 200 7 extra
2026-03-01T11:00:05Z GET /y 600 1

EOF
: > "$E"

# run <name> [args...]  -> $T/<name>.out, $T/<name>.err, RC
run() {
    local name=$1; shift
    TMPDIR="$TD" timeout 20 "$S" "$@" >"$T/$name.out" 2>"$T/$name.err" </dev/null
    RC=$?
    [ $RC -eq 124 ] && fail "'logsum.sh $*' did not finish within 20 seconds (is it waiting on stdin?)."
    return 0
}
expect_out() {  # expect_out <name> <description> <expected stdout>
    local got; got=$(cat "$T/$1.out")
    if [ "$got" != "$3" ]; then
        printf 'expected stdout:\n%s\n\ngot:\n%s\n' "$3" "$got" >&2
        fail "$2: stdout is not what the contract says."
    fi
}
expect_rc() { [ "$RC" -eq "$2" ] || fail "$1: exit code $RC, expected $2."; }
expect_err_lines() {
    local n; n=$(grep -c '' "$T/$1.err")
    [ "$n" -eq "$3" ] || { sed 's/^/    stderr: /' "$T/$1.err" >&2; fail "$2: expected $3 line(s) on stderr, got $n."; }
}

A_OUT='requests=7
2xx=4
3xx=1
4xx=1
5xx=0
slowest=/api/report 900'
B_OUT='requests=3
2xx=1
3xx=0
4xx=0
5xx=2
slowest=/api/users 1500'
AB_OUT='requests=10
2xx=5
3xx=1
4xx=1
5xx=2
slowest=/api/users 1500'
EMPTY_OUT='requests=0
2xx=0
3xx=0
4xx=0
5xx=0
slowest=-'

# ------------------------------------------------------------- behaviour --
info "one healthy file"
run a "$A"
expect_out a "logsum.sh a.log" "$A_OUT"
expect_rc "logsum.sh a.log (no 5xx)" 0
expect_err_lines a "logsum.sh a.log (two malformed lines: 5 and 9)" 2
grep -qF "$A:5" "$T/a.err" && grep -qF "$A:9" "$T/a.err" \
    || { sed 's/^/    stderr: /' "$T/a.err" >&2; fail "malformed-line messages must contain '<file>:<line>', e.g. '$A:5'."; }

info "one unhealthy file"
run b "$B"
expect_out b "logsum.sh b.log" "$B_OUT"
expect_rc "logsum.sh b.log (has 5xx)" 3
expect_err_lines b "logsum.sh b.log (three malformed lines: 4, 5 and 6)" 3

info "two files together, with -t"
run ab -t 1000 "$A" "$B"
expect_out ab "logsum.sh -t 1000 a.log b.log" "$AB_OUT
slow=2"
expect_rc "logsum.sh -t 1000 a.log b.log" 3
run ab2 -t 100 "$A"
expect_out ab2 "logsum.sh -t 100 a.log (>= is inclusive: 120, 340, 900, 900)" "$A_OUT
slow=4"
run ab3 -t 0 "$E"
expect_out ab3 "logsum.sh -t 0 empty.log" "$EMPTY_OUT
slow=0"

info "stdin"
TMPDIR="$TD" timeout 20 "$S" <"$A" >"$T/s1.out" 2>"$T/s1.err"; RC=$?
expect_out s1 "logsum.sh < a.log" "$A_OUT"; expect_rc "logsum.sh < a.log" 0
grep -qF -- "-:5" "$T/s1.err" || fail "reading stdin, malformed-line messages must name the file as '-' (e.g. '-:5')."
TMPDIR="$TD" timeout 20 "$S" -t 1000 - <"$B" >"$T/s2.out" 2>"$T/s2.err"; RC=$?
expect_out s2 "logsum.sh -t 1000 - < b.log" "$B_OUT
slow=2"; expect_rc "logsum.sh -t 1000 - < b.log" 3
TMPDIR="$TD" timeout 20 "$S" "$A" - <"$B" >"$T/s3.out" 2>"$T/s3.err"; RC=$?
expect_out s3 "logsum.sh a.log - < b.log" "$AB_OUT"; expect_rc "logsum.sh a.log - < b.log" 3

info "empty input"
run e "$E"
expect_out e "logsum.sh empty.log" "$EMPTY_OUT"; expect_rc "logsum.sh empty.log" 0

info "usage and input errors"
check_usage() {  # check_usage <desc> args...
    local desc=$1; shift
    run u "$@"
    expect_rc "$desc" 2
    [ -s "$T/u.out" ] && fail "$desc: printed to stdout on an error. The contract says nothing on stdout."
    [ -s "$T/u.err" ] || fail "$desc: exit 2 but no message on stderr."
    return 0
}
check_usage "logsum.sh missing.log"            "$T/missing.log"
check_usage "logsum.sh a.log missing.log"      "$A" "$T/missing.log"
check_usage "logsum.sh -x a.log"               -x "$A"
check_usage "logsum.sh -t abc a.log"           -t abc "$A"
check_usage "logsum.sh -t -5 a.log"            -t -5 "$A"
check_usage "logsum.sh a.log -t (no value)"    -t
if [ "$(id -u)" -ne 0 ]; then
    cp "$A" "$T/locked.log"; chmod 000 "$T/locked.log"
    check_usage "logsum.sh unreadable.log"     "$T/locked.log"
else
    info "running as root: skipping the unreadable-file case"
fi

info "speed: 20,000 lines"
awk 'BEGIN { for (i = 1; i <= 20000; i++) {
        m = i % 10; s = (m < 7) ? 200 : (m == 7 ? 302 : (m == 8 ? 404 : 500));
        printf "2026-03-02T00:00:00Z GET /p/%d %d %d\n", i, s, (i * 37) % 5000 } }' > "$T/big.log"
BIG_OUT=$(awk '{ n++; c[substr($4,1,1)]++; if ($5 > max || n == 1) { max = $5; p = $3 } }
    END { printf "requests=%d\n2xx=%d\n3xx=%d\n4xx=%d\n5xx=%d\nslowest=%s %d\n", n, c[2], c[3], c[4], c[5], p, max }' "$T/big.log")
start=$SECONDS
run big "$T/big.log"
elapsed=$((SECONDS - start))
expect_out big "logsum.sh big.log" "$BIG_OUT"
expect_rc "logsum.sh big.log" 3
[ $elapsed -lt 15 ] || fail "20,000 lines took ${elapsed}s (limit 15s). Look for a command started once per line."

info "no temp files left after normal runs"
[ -z "$(ls -A "$TD")" ] || fail "temp files were left in \$TMPDIR after normal runs: $(ls -A "$TD" | head -3 | tr '\n' ' ')"

info "SIGTERM while reading a slow stdin"
mkfifo "$T/fifo"
set -m                                   # job control: the background job gets its own process group
TMPDIR="$TD" "$S" - <"$T/fifo" >"$T/sig.out" 2>"$T/sig.err" &
pid=$!
exec 3>"$T/fifo"                         # open the writer; the script's stdin open completes
head -n 6 "$A" >&3                       # some input, then keep the pipe open
sleep 1
kill -0 "$pid" 2>/dev/null || { set +m; fail "logsum.sh exited before end of input (it should still be reading stdin)."; }
kill -TERM -- "-$pid" 2>/dev/null
deadline=$((SECONDS + 3))
while kill -0 "$pid" 2>/dev/null && [ $SECONDS -le $deadline ]; do sleep 0.2; done
if kill -0 "$pid" 2>/dev/null; then
    kill -KILL -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null; set +m
    fail "logsum.sh was still running 3 seconds after SIGTERM."
fi
wait "$pid" 2>/dev/null; RC=$?
set +m
exec 3>&-
sleep 0.5
left=$(pgrep -g "$pid" 2>/dev/null | tr '\n' ' ')
if [ -n "$left" ]; then
    kill -KILL -- "-$pid" 2>/dev/null
    fail "processes from logsum.sh's process group were still running after SIGTERM (PIDs: $left)."
fi
[ $RC -eq 143 ] || fail "after SIGTERM logsum.sh exited with $RC, expected 143 (128 + 15)."
[ -z "$(ls -A "$TD")" ] || fail "temp files were left in \$TMPDIR after SIGTERM: $(ls -A "$TD" | head -3 | tr '\n' ' ')"

pass "logsum.sh keeps the whole contract: output, exit codes, errors, speed and SIGTERM."
