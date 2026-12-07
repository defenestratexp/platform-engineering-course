#!/usr/bin/env bash
# l03 verify, from the outside:
#   1. echo runs 2 ready replicas, and a replacement pod becomes ready on its own
#   2. from the client pod, http://echo/cgi-bin/whoami answers, from more than one pod,
#      and the app sees the client pod's own address
#   3. from the client pod, http://echo:9100/ returns the metrics page
#   4. echo-public is still a NodePort; a partner outside the cluster (a container on the
#      k3d Docker network) gets an answer from every node that runs an echo pod, and the
#      app sees the partner's real address
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_docker
require_cmd jq
NS=m06-l03

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
kc -n "$NS" get pod client >/dev/null 2>&1 || unrunnable "pod client is gone. ./teardown.sh && ./setup.sh"
client_ip=$(kc -n "$NS" get pod client -o jsonpath='{.status.podIP}')

# 1. Ready replicas, and readiness that survives a pod replacement.
kc -n "$NS" get deploy echo >/dev/null 2>&1 || fail "deployment echo does not exist."
kc -n "$NS" rollout status deploy/echo --timeout=60s >/dev/null 2>&1 \
    || fail "deployment echo never becomes fully ready. Look at the pods' conditions: kubectl -n $NS get pods -o wide, and describe one."
[ "$(k8s_ready_replicas "$NS" echo)" -ge 2 ] || fail "echo needs at least 2 ready replicas."
victim=$(kc -n "$NS" get pods -l app=echo -o json | jq -r '[.items[] | select(.metadata.deletionTimestamp == null)][0].metadata.name')
info "replacing $victim to check a fresh pod gets ready by itself"
kc -n "$NS" delete pod "$victim" --wait=true >/dev/null 2>&1
fresh_ready() {
    kc -n "$NS" get pods -l app=echo -o json | jq -e --arg v "$victim" \
        '[.items[] | select(.metadata.name != $v and .metadata.deletionTimestamp == null)
          | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))] | length >= 2' >/dev/null
}
wait_for 90 fresh_ready || fail "after a pod was replaced, the new pod did not become Ready within 90s. Whatever made the old ones ready doesn't happen on its own."

in_client() { kc -n "$NS" exec client -- "$@" 2>/dev/null; }

# 2. The http port.
info "client -> http://echo/cgi-bin/whoami"
check_http_svc() { in_client wget -qO- -T3 http://echo/cgi-bin/whoami | grep -q '^pod=echo-'; }
wait_for 30 check_http_svc || fail "http://echo/cgi-bin/whoami from the client pod does not answer. Check the Service's ports against the pods: kubectl -n $NS get endpointslices -o yaml"
pods_seen=""
for _ in $(seq 1 16); do
    line=$(in_client wget -qO- -T3 http://echo/cgi-bin/whoami)
    case "$line" in pod=echo-*) ;; *) fail "a request through the echo Service failed: '${line:-no answer}'." ;; esac
    seen=${line##*client=}
    [ "$seen" = "$client_ip" ] || fail "through the ClusterIP the app saw client=$seen, not the client pod's address $client_ip."
    pods_seen="$pods_seen ${line%% *}"
done
[ "$(tr ' ' '\n' <<<"$pods_seen" | sed '/^$/d' | sort -u | wc -l)" -ge 2 ] \
    || fail "16 requests through the echo Service all landed on one pod; both replicas should be serving."

# 3. The metrics port.
info "client -> http://echo:9100/"
body=$(in_client wget -qO- -T3 http://echo:9100/)
[ "$body" = "metrics ok" ] || fail "http://echo:9100/ returned '${body:-nothing}', expected the metrics page ('metrics ok')."

# 4. The partner path through the node port.
svc=$(kc -n "$NS" get svc echo-public -o json 2>/dev/null) || fail "service echo-public does not exist."
type=$(jq -r .spec.type <<<"$svc")
[ "$type" = NodePort ] || [ "$type" = LoadBalancer ] || fail "echo-public must stay reachable on a node port (it is type $type)."
np=$(jq -r '.spec.ports[] | select(.port == 80) | .nodePort // empty' <<<"$svc")
[ -n "$np" ] || fail "echo-public has no node port for port 80."
first_node=$(kc get nodes -o jsonpath='{.items[0].metadata.name}')
net=$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$first_node" 2>/dev/null | awk '{print $1}')
[ -n "$net" ] || unrunnable "cannot find the Docker network of node $first_node; this check needs a k3d cluster."

nodes=$(kc -n "$NS" get pods -l app=echo -o json | jq -r '.items[] | select(.metadata.deletionTimestamp == null)
    | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .spec.nodeName' | sort -u)
for nd in $nodes; do
    nip=$(kc get node "$nd" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
    info "partner -> $nd ($nip:$np)"
    docker rm -f m06-l03-partner >/dev/null 2>&1
    out=$(docker run --rm --name m06-l03-partner --network "$net" busybox:1.36.1 sh -c \
        "ip -4 -o addr show eth0 | awk '{print \$4}' | cut -d/ -f1; wget -qO- -T5 http://$nip:$np/cgi-bin/whoami" 2>/dev/null)
    me=$(sed -n 1p <<<"$out"); line=$(sed -n 2p <<<"$out")
    case "$line" in pod=echo-*) ;; *) fail "a partner request to $nip:$np (node $nd, which runs an echo pod) got no answer." ;; esac
    seen=${line##*client=}
    [ "$seen" = "$me" ] || fail "through the node port on $nd the app logged client=$seen, but the partner's address is $me."
done

pass "echo serves both ports through its Service, new pods get ready on their own, and partners' real addresses reach the app."
