#!/usr/bin/env bash
# Grades the logagg in work/ against the original starter/ on the same machine, in the
# same run. Everything happens in a temporary directory:
#   1. gofmt, go vet, at least one benchmark, and go test -race
#   2. fresh corpora (different seeds from work/corpus) are generated; the starter's output
#      on each is the expected output, and yours must match it byte for byte, with any
#      -workers value, for directories and named files, and for the error cases
#   3. a -race build of logagg is run on a corpus with -workers 8
#   4. -cpuprofile and -memprofile must write profiles that go tool pprof can read
#   5. speed: the starter and your build run interleaved on a ~200 MB corpus, median of
#      5 rounds each; yours must be at least 5x faster
#   6. allocations: a hidden benchmark calls run() on a 200,000-line corpus and reads
#      allocs/op, which must be at most 20,000
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd tar
require_cmd cmp

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

RATIO_MIN=5
ALLOC_MAX=20000
ROUNDS=5

T=$(mktemp -d "${TMPDIR:-/tmp}/l09-verify.XXXXXX"); trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/src"
tar -C "$W" --exclude=./corpus -cf - . | tar -C "$T/src" -xf - || unrunnable "could not copy work/."
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

# ------------------------------------------------------------- 1. hygiene ----
cd "$T/src"
info "gofmt, go vet, benchmarks present, go test -race"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
go test -list '^Benchmark' . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test -list failed."; }
grep -q '^Benchmark' "$T/.out" || fail "work/ has no benchmarks. Write at least one func BenchmarkXxx(b *testing.B) in a _test.go file."
go test -race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test -race fails."; }

go build -o "$T/cand" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build failed (the main package must be at the root of work/)."; }
go build -race -o "$T/cand-race" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -race failed."; }
( cd "$DRILL_DIR/starter" && go build -o "$T/base" . ) >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "could not build the original starter/ (do not edit it)."; }
( cd "$DRILL_DIR/gen" && go build -o "$T/loggen" . ) >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "could not build the corpus generator in gen/."; }

info "generating hidden corpora"
"$T/loggen" -out "$T/small" -seed 101 -files 12 -lines 3000 -edge >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "corpus generation failed."; }
"$T/loggen" -out "$T/alloc" -seed 202 -files 20 -lines 10000 >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "corpus generation failed."; }
"$T/loggen" -out "$T/big" -seed 303 >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "corpus generation failed (is there ~250 MB free in ${TMPDIR:-/tmp}?)."; }

# ---------------------------------------------------------- 2. correctness ----
# same <desc> <args...>: the starter and your build must agree on stdout and exit code.
same() {
    local desc=$1; shift
    "$T/base" "$@" >"$T/want" 2>/dev/null; local wc=$?
    "$T/cand" "$@" >"$T/got" 2>"$T/got.err"; local gc=$?
    [ $wc = $gc ] || { show "$T/got.err"; fail "$desc: exit $gc, want $wc."; }
    if ! cmp -s "$T/want" "$T/got"; then
        info "first difference (want, then got):"
        diff "$T/want" "$T/got" 2>/dev/null | head -n 8 | sed 's/^/    /' >&2
        fail "$desc: output is not byte-identical to the starter's."
    fi
    if [ $wc != 0 ]; then
        [ -s "$T/got" ] && fail "$desc: stdout must be empty when the exit code isn't 0."
        [ -s "$T/got.err" ] || fail "$desc: say what went wrong on stderr."
    fi
    return 0
}

info "correctness against the starter on hidden corpora"
same "logagg DIR" "$T/small"
same "logagg -workers 1 DIR" -workers 1 "$T/small"
same "logagg -workers 7 DIR" -workers 7 "$T/small"
same "logagg -workers 64 DIR" -workers 64 "$T/small"
same "logagg on the edge cases" "$T/small/edge"
same "logagg -workers 3 on the edge cases" -workers 3 "$T/small/edge"
same "logagg with named files" "$T/small/edge/deeper/plain-named-file" "$T/small/edge/odd-but-valid.log" "$T/small/web-03/access-002.log"
same "logagg with a directory and a file" "$T/small/web-01" "$T/small/web-02/access-001.log" "$T/small/edge/empty.log"
same "logagg with no arguments"
same "logagg -workers 0 DIR" -workers 0 "$T/small"
same "logagg with a path that doesn't exist" "$T/small" "$T/nope"
if [ "$(id -u)" != 0 ]; then
    mkdir -p "$T/locked" && cp "$T/small/web-01/access-000.log" "$T/locked/a.log" \
        && cp "$T/small/web-01/access-008.log" "$T/locked/b.log" && chmod 000 "$T/locked/b.log"
    same "logagg with an unreadable file" -workers 2 "$T/locked"
fi

# ------------------------------------------------------------------ 3. race ----
info "race detector: -workers 8 on a hidden corpus"
"$T/base" "$T/small" >"$T/want" 2>/dev/null
"$T/cand-race" -workers 8 "$T/small" >"$T/got" 2>"$T/got.err"; rc=$?
[ $rc = 0 ] || { show "$T/got.err"; fail "the -race build exited $rc (66 means the race detector found a data race)."; }
cmp -s "$T/want" "$T/got" || fail "the -race build with -workers 8 printed different output."

# -------------------------------------------------------------- 4. profiles ----
info "-cpuprofile and -memprofile"
"$T/base" "$T/big" >"$T/want-big" 2>/dev/null || unrunnable "the starter failed on the big corpus."
"$T/cand" -cpuprofile "$T/cpu.pprof" -memprofile "$T/mem.pprof" "$T/big" >"$T/got" 2>"$T/got.err" \
    || { show "$T/got.err"; fail "logagg -cpuprofile F -memprofile F DIR failed."; }
cmp -s "$T/want-big" "$T/got" || fail "output on the big corpus differs from the starter's (with -cpuprofile and -memprofile set)."
[ -s "$T/cpu.pprof" ] || fail "-cpuprofile did not write a profile."
[ -s "$T/mem.pprof" ] || fail "-memprofile did not write a profile."
go tool pprof -top "$T/cand" "$T/cpu.pprof" >"$T/.out" 2>&1 || { show "$T/.out"; fail "go tool pprof cannot read the -cpuprofile file."; }
go tool pprof -top -sample_index=alloc_space "$T/cand" "$T/mem.pprof" >"$T/.out" 2>&1 \
    || { show "$T/.out"; fail "go tool pprof cannot read the -memprofile file as an allocation profile."; }

# ----------------------------------------------------------------- 5. speed ----
ms() { local s e; s=$(date +%s%N); "$@" >/dev/null 2>&1; e=$(date +%s%N); echo $(( (e - s) / 1000000 )); }
median() { sort -n | awk '{a[NR]=$1} END {print (NR%2) ? a[(NR+1)/2] : (a[NR/2]+a[NR/2+1])/2}'; }

info "speed: starter vs yours on ~200 MB, interleaved, $ROUNDS rounds (about a minute)"
"$T/cand" "$T/big" >/dev/null 2>&1   # warm the page cache for both
: >"$T/tb"; : >"$T/tc"
for i in $(seq 1 $ROUNDS); do
    if [ $((i % 2)) = 1 ]; then
        ms "$T/base" "$T/big" >>"$T/tb"; ms "$T/cand" "$T/big" >>"$T/tc"
    else
        ms "$T/cand" "$T/big" >>"$T/tc"; ms "$T/base" "$T/big" >>"$T/tb"
    fi
done
mb=$(median <"$T/tb"); mc=$(median <"$T/tc")
[ "$mc" = 0 ] && mc=1
ratio=$(awk -v b="$mb" -v c="$mc" 'BEGIN {printf "%.1f", b / c}')
info "starter median ${mb} ms, yours ${mc} ms: ${ratio}x"
awk -v b="$mb" -v c="$mc" -v m="$RATIO_MIN" 'BEGIN {exit !(b / c >= m)}' \
    || fail "logagg is ${ratio}x faster than the starter; it must be at least ${RATIO_MIN}x (starter ${mb} ms, yours ${mc} ms; times: starter $(tr '\n' ' ' <"$T/tb")| yours $(tr '\n' ' ' <"$T/tc"))."

# ----------------------------------------------------------- 6. allocations ----
info "allocations: hidden benchmark over 200,000 lines"
cat >"$T/src/zz_verify_alloc_test.go" <<'GO'
package main

import (
	"io"
	"os"
	"testing"
)

func BenchmarkVerifyAllocs(b *testing.B) {
	dir := os.Getenv("LOGAGG_VERIFY_CORPUS")
	b.ReportAllocs()
	for b.Loop() {
		if code := run([]string{dir}, io.Discard, io.Discard); code != 0 {
			b.Fatalf("run exited %d", code)
		}
	}
}
GO
LOGAGG_VERIFY_CORPUS="$T/alloc" go test -run '^$' -bench '^BenchmarkVerifyAllocs$' -benchtime=3x -count=1 . >"$T/.out" 2>&1 \
    || { show "$T/.out"; fail "the hidden benchmark did not build or run. It calls run(args []string, stdout, stderr io.Writer) int in package main."; }
allocs=$(awk '/^BenchmarkVerifyAllocs/ {for (i = 1; i < NF; i++) if ($(i+1) == "allocs/op") print $i}' "$T/.out")
[ -n "$allocs" ] || { show "$T/.out"; unrunnable "could not read allocs/op from the hidden benchmark."; }
info "allocs/op: $allocs (budget $ALLOC_MAX)"
[ "$allocs" -le "$ALLOC_MAX" ] || fail "run() makes $allocs allocations for 200,000 lines; the budget is $ALLOC_MAX (0.1 per line)."

pass "logagg matches the starter byte for byte, is race-free, writes profiles, runs ${ratio}x faster and makes $allocs allocs/op."
