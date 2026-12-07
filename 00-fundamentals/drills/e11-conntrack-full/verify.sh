#!/usr/bin/env bash
# Objective pass/fail for e11-conntrack-full. No self-grading.
#
# Asserts the SYMPTOM is gone: from inside edge-01, 200 fresh connections to rates, one
# after another, each finish (connect + answer) within 500 ms. A dropped SYN costs a
# full second before the retry, so one drop fails the run.
# Also asserts the box's firewall policy is intact (the INVALID-drop rule): turning the
# firewall off is not a fix. Any other viable fix passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
C=e11-edge
[ "$(docker inspect -f '{{.State.Running}}' $C 2>/dev/null)" = true ] || unrunnable "$C is not running - run ./setup.sh (or docker start $C)."
docker exec $C iptables -S INPUT 2>/dev/null | grep -q -- '--ctstate INVALID -j DROP' \
    || fail "edge-01's firewall policy (drop INVALID) is gone. Put it back; the fix is elsewhere."

res=$(docker exec -i $C python3 - <<'PY'
import socket, time
bad = []
for i in range(200):
    t0 = time.monotonic()
    try:
        s = socket.create_connection(("127.0.0.1", 9000), timeout=1.5)
        s.sendall(b"RATE EURUSD\n"); s.recv(64); s.close()
        ms = (time.monotonic() - t0) * 1000
        if ms > 500: bad.append(f"#{i} {ms:.0f}ms")
    except OSError as e:
        bad.append(f"#{i} {e}")
    if len(bad) >= 5: break
print(len(bad), " ".join(bad[:5]))
PY
)
n=${res%% *}
cnt=$(docker exec $C cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null)
info "200 connections: ${n:-?} slow or failed; edge-01 tracks ${cnt:-?} connections, limit $(cat /proc/sys/net/netfilter/nf_conntrack_max)"
[ "${n:-1}" = 0 ] || fail "$n connections to rates were dropped or slow (stopped counting at 5) (${res#* })."
pass "200/200 fresh connections to rates in under 500 ms, firewall policy intact."
