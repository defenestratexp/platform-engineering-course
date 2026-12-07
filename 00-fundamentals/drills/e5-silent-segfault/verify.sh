#!/usr/bin/env bash
# Objective pass/fail for e5-silent-segfault. No self-grading.
#
# The deliverable is evidence, not a fix: evidence.txt in this directory, the thing you
# would hand the engineer who owns the code. It must contain:
#   - the signal (SIGSEGV / signal 11)
#   - the faulting object (the shared library, by name) and the fault's offset inside
#     it, as the kernel's segfault line or a core file reports it. The offset is checked
#     against the library's real symbol table, so it has to come from the actual crash.
#   - a backtrace (gdb "bt") whose frame #0 names the faulting function and which shows
#     at least one caller frame
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd nm
LIB="$DRILL_DIR/work/lib/libcsvx.so.1"
[ -f "$LIB" ] || unrunnable "$LIB is missing - run ./setup.sh."
E="$DRILL_DIR/evidence.txt"
[ -s "$E" ] || fail "no evidence.txt yet. Collect the evidence into $E."

grep -Eqi 'SIGSEGV|signal 11|segmentation fault' "$E" || fail "evidence.txt does not name the signal."
grep -q 'libcsvx\.so\.1' "$E" || fail "evidence.txt does not name the object the fault happened in."

# Where does it really die? Ask gdb, then hold the evidence to that.
fn=$(cd "$DRILL_DIR/work" && gdb -q -batch -ex run -ex bt --args ./bin/ledgerstat ledger-2026-11.csv 2>/dev/null \
     | sed -n 's/^#0 \+\(0x[0-9a-f]* in \)\{0,1\}\([A-Za-z_][A-Za-z0-9_]*\) .*/\2/p' | head -n1)
[ -n "$fn" ] || unrunnable "could not reproduce the crash under gdb - run ./setup.sh."
read -r start size < <(nm -S --defined-only "$LIB" | awk -v f="$fn" '$4==f {print $1, $2}')
[ -n "${size:-}" ] || unrunnable "$fn not found in libcsvx.so.1."
s=$((16#$start)); z=$((16#$size)); hit=""

# The kernel's form: libcsvx.so.1[<offset>,...], or any hex offset inside the function.
while read -r tok; do
    t=$((16#${tok#0x}))
    if [ $t -ge $s ] && [ $t -lt $((s + z)) ]; then hit=$tok; break; fi
done < <(grep -oE '\b(0x)?[0-9a-fA-F]{3,8}\b' "$E" | sort -u)
# gdb's form: <csvx_trim_field+16> or "csvx_trim_field + 16".
if [ -z "$hit" ]; then
    o=$(grep -oE "\b${fn}[[:space:]]*\+[[:space:]]*(0x[0-9a-fA-F]+|[0-9]+)" "$E" | head -n1 | sed 's/.*+[[:space:]]*//')
    [ -n "$o" ] && [ $((o)) -gt 0 ] && [ $((o)) -lt $z ] && hit="$fn+$o"
fi
[ -n "$hit" ] || fail "evidence.txt has no offset inside the function that actually faults. The kernel's segfault line (or the core) gives it."
info "offset $hit is inside the faulting function"

grep -Eq "^[[:space:]]*#0[[:space:]].*\b${fn}\b" "$E" \
    || fail "the backtrace's frame #0 does not name the faulting function, or there is no backtrace."
grep -Eq '^[[:space:]]*#[1-9][[:space:]]+.*\bin\b' "$E" \
    || fail "the backtrace has only frame #0. Who called it?"
pass "evidence names SIGSEGV in ${fn}() at libcsvx.so.1+${hit} with a backtrace."
