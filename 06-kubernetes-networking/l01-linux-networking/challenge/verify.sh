#!/usr/bin/env bash
# l01 verify: grades the node's pod network from the outside, by sending traffic.
#   - pod-a and pod-b keep their addresses (10.244.1.10, 10.244.1.11)
#   - pod-a and pod-b reach each other, WITHOUT NAT (each sees the other's real IP)
#   - a 1 MiB transfer works pod-a -> pod-b and pod-b -> pod-a
#   - both pods reach the internet container, and pod-b can download a 2 MiB file from it
#   - the internet container was not taught a route back to the pod range (it must not
#     need one: the node has to masquerade)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
NODE=m06-l01-node INET=m06-l01-internet

running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }
running "$NODE" && running "$INET" || unrunnable "the lab containers are not running. Run ./setup.sh."
INET_IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$INET")
[ -n "$INET_IP" ] || unrunnable "cannot find the internet container's address."

n() { docker exec "$NODE" "$@"; }
in_pod() { local p=$1; shift; docker exec "$NODE" ip netns exec "$p" "$@"; }

# 0. The pods are still pods, with the addresses everything else expects.
for spec in pod-a:10.244.1.10 pod-b:10.244.1.11; do
    p=${spec%%:*} ip=${spec#*:}
    in_pod "$p" true 2>/dev/null || fail "network namespace $p is gone. Pods are not recreated in this lab; ./teardown.sh && ./setup.sh to start again."
    in_pod "$p" ip -4 -o addr show dev eth0 2>/dev/null | grep -q " $ip/24 " \
        || fail "$p's eth0 no longer has $ip/24. Fix the path, not the pod's identity."
done
docker exec "$INET" ip route 2>/dev/null | grep -q '10\.244\.' \
    && fail "the internet container has a route to 10.244.x. The internet knows nothing about your pod range; the node has to make pod traffic look like its own."

# 1. Pod to pod, both directions.
info "pod-a <-> pod-b: ping"
in_pod pod-a ping -c1 -W2 10.244.1.11 >/dev/null 2>&1 || fail "pod-a cannot ping pod-b (10.244.1.11)."
in_pod pod-b ping -c1 -W2 10.244.1.10 >/dev/null 2>&1 || fail "pod-b cannot ping pod-a (10.244.1.10)."

# 2. Pod to pod without NAT: the receiver must see the sender's own address.
info "pod-a -> pod-b: does pod-b see pod-a's real address?"
docker exec -d "$NODE" ip netns exec pod-b socat -T5 TCP-LISTEN:7001,reuseaddr SYSTEM:'echo $SOCAT_PEERADDR'
sleep 1
seen=$(in_pod pod-a timeout 6 socat -T5 - TCP:10.244.1.11:7001 </dev/null 2>/dev/null | tr -d '[:space:]')
[ -n "$seen" ] || fail "pod-a could not open a TCP connection to pod-b:7001."
[ "$seen" = 10.244.1.10 ] || fail "pod-b saw the connection come from $seen, not 10.244.1.10. Pod-to-pod traffic must not be NATed: look at what your NAT rule matches."

# 3. Large transfers, both directions.
n sh -c 'head -c 1048576 /dev/urandom > /tmp/m06-tx' || fail "could not create a test file in the node."
want=$(n sha256sum /tmp/m06-tx | cut -d' ' -f1)
xfer() {  # xfer <from-pod> <to-pod> <to-ip>
    n rm -f /tmp/m06-rx
    docker exec -d "$NODE" ip netns exec "$2" socat -u -T10 TCP-LISTEN:7002,reuseaddr OPEN:/tmp/m06-rx,creat,trunc
    sleep 1
    in_pod "$1" timeout 15 socat -u FILE:/tmp/m06-tx TCP:"$3":7002 >/dev/null 2>&1
    sleep 1
    [ "$(n sha256sum /tmp/m06-rx 2>/dev/null | cut -d' ' -f1)" = "$want" ]
}
info "1 MiB pod-a -> pod-b"
xfer pod-a pod-b 10.244.1.11 || fail "a 1 MiB transfer from pod-a to pod-b did not arrive intact (small packets work, big ones don't?)."
info "1 MiB pod-b -> pod-a"
xfer pod-b pod-a 10.244.1.10 || fail "a 1 MiB transfer from pod-b to pod-a did not arrive intact (small packets work, big ones don't?)."

# 4. Pods to the internet.
for p in pod-a pod-b; do
    info "$p -> internet"
    body=$(in_pod "$p" curl -sS -m 5 "http://$INET_IP/index.html" 2>&1)
    [ "$body" = "hello from the internet" ] || fail "$p cannot fetch http://$INET_IP/ : ${body:-no response}"
done
info "pod-b downloads 2 MiB from the internet"
want=$(docker exec "$INET" sha256sum /www/blob | cut -d' ' -f1)
in_pod pod-b curl -sS -m 20 -o /tmp/m06-blob "http://$INET_IP/blob" >/dev/null 2>&1 \
    || fail "pod-b could not download http://$INET_IP/blob within 20s."
[ "$(n sha256sum /tmp/m06-blob | cut -d' ' -f1)" = "$want" ] || fail "pod-b's download of /blob is corrupt or incomplete."
n rm -f /tmp/m06-tx /tmp/m06-rx /tmp/m06-blob

pass "both pods talk to each other without NAT, move large payloads, and reach the internet."
