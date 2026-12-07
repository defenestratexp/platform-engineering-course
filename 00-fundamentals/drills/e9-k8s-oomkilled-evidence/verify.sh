#!/usr/bin/env bash
# Objective pass/fail for e9-k8s-oomkilled-evidence. No self-grading.
#
# Two halves.
# 1. evidence.txt in this directory, from the ORIGINAL failing pod (its UID is recorded
#    by setup.sh), must contain:
#      - the pod's memory.events from its cgroup on the node, with oom_kill >= 1, and
#        the cgroup path (which carries the pod UID)
#      - the kernel's line for the kill (dmesg / journalctl -k)
#      - kubectl's lastState for the container: OOMKilled, exit code 137
#      - a line "Verdict: limit ..." or "Verdict: eviction ...": the container's own
#        memory limit, or node-pressure eviction, then the evidence that decides it
# 2. The Job completes the full 160 MB rollup, with a memory limit still set (<= 1Gi).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=drill-e9
uid=$(cat "$DRILL_DIR/.state/pod-uid" 2>/dev/null) || unrunnable "no drill state - run ./setup.sh."
kc get ns $NS >/dev/null 2>&1 || unrunnable "namespace $NS is gone - run ./setup.sh."

E="$DRILL_DIR/evidence.txt"
[ -s "$E" ] || fail "no evidence.txt yet. Collect the evidence from the failing pod into $E."
u1=$uid; u2=${uid//-/_}
grep -Eq "pod($u1|$u2)" "$E" \
    || fail "evidence.txt has no cgroup path for the failing pod (pod$uid). Go to the node and find its cgroup."
ok=$(awk '$1=="oom_kill" && $2+0>=1 {print "y"; exit}' "$E")
[ "$ok" = y ] || fail "evidence.txt has no memory.events 'oom_kill N' line with N >= 1."
grep -Eqi 'Memory cgroup out of memory|oom-kill:.*CONSTRAINT_MEMCG|oom_memcg=|Killed process [0-9]+' "$E" \
    || fail "evidence.txt has no kernel log line for the kill."
grep -q 'OOMKilled' "$E" || fail "evidence.txt does not show kubectl's lastState reason."
grep -Eq '\b137\b' "$E" || fail "evidence.txt does not show the exit code."
v=$(grep -Ei '^[[:space:]]*verdict:' "$E" | tail -n1 | sed -E 's/^[[:space:]]*[Vv][Ee][Rr][Dd][Ii][Cc][Tt]:[[:space:]]*//' | tr 'A-Z' 'a-z')
[ -n "$v" ] || fail "evidence.txt has no 'Verdict:' line."
case "$v" in
    limit*|container-limit*|"container limit"*) ;;
    evict*|node*) fail "the Verdict says eviction / node pressure. Look again at what the evidence says." ;;
    *) fail "the Verdict line must start with 'limit' or 'eviction' (then the reason): got '$v'." ;;
esac
info "evidence: ok"

done_ok() { [ "$(kc -n $NS get job invoice-rollup -o jsonpath='{.status.succeeded}' 2>/dev/null)" = 1 ]; }
info "waiting up to 3m for the job to complete..."
wait_for 180 done_ok || fail "the invoice-rollup Job has not completed."
P=$(kc -n $NS get pods -l app.kubernetes.io/name=invoice-rollup --field-selector=status.phase=Succeeded -o jsonpath='{.items[0].metadata.name}')
lim=$(kc -n $NS get pod "$P" -o jsonpath='{.spec.containers[0].resources.limits.memory}')
[ -n "$lim" ] || fail "the rollup ran with NO memory limit. Size the limit; don't remove it."
bytes=$(python3 -c "
import re,sys; v=sys.argv[1]; m=re.fullmatch(r'(\d+)([KMGT]i?)?',v)
u={'':1,'K':1e3,'M':1e6,'G':1e9,'T':1e12,'Ki':1024,'Mi':1024**2,'Gi':1024**3,'Ti':1024**4}
print(int(int(m.group(1))*u[m.group(2) or '']) if m else -1)" "$lim")
[ "$bytes" -gt 0 ] && [ "$bytes" -le $((1024 * 1024 * 1024)) ] || fail "memory limit $lim is not a sized limit (<= 1Gi)."
kc -n $NS logs "$P" 2>/dev/null | grep -q 'rollup complete: 160 MB' \
    || fail "the job completed without building the full 160 MB index. Shrinking the work is not the fix."
pass "evidence names a container-limit OOM kill; the rollup completes 160 MB inside a $lim limit."
