#!/usr/bin/env bash
# l02 verify: runs work/inspect.sh for every pod in m06-l02 plus a fresh probe pod it
# creates on a random node, and compares each answer with ground truth gathered
# independently from the API server and from inside the k3d node containers.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_docker
require_cmd jq
NS=m06-l02
SCRIPT="$DRILL_DIR/work/inspect.sh"
export KUBE_CONTEXT="$DRILL_KUBE_CONTEXT"

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
[ -f "$SCRIPT" ] || fail "work/inspect.sh does not exist yet."
[ -x "$SCRIPT" ] || fail "work/inspect.sh is not executable (chmod +x)."

nodes=$(kc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')
for nd in $nodes; do
    docker inspect "$nd" >/dev/null 2>&1 || unrunnable "node $nd is not a local Docker container; this lab needs a k3d cluster."
done

# A fresh pod nobody has seen before, so answers can't be hard-coded.
probe="probe-$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')"
target=$(printf '%s\n' $nodes | shuf -n1)
cleanup() { kc -n "$NS" delete pod "$probe" --ignore-not-found --wait=false >/dev/null 2>&1; }
trap cleanup EXIT
kc -n "$NS" run "$probe" --image=busybox:1.36.1 --restart=Never \
    --overrides="{\"spec\":{\"nodeName\":\"$target\",\"terminationGracePeriodSeconds\":1}}" \
    --command -- sleep 600 >/dev/null || unrunnable "could not create the probe pod."
kc -n "$NS" wait --for=condition=Ready "pod/$probe" --timeout=90s >/dev/null 2>&1 || unrunnable "probe pod never became Ready."

route_field() {  # route_field <node> <ip> dev|via
    docker exec "$1" ip -o route get "$2" 2>/dev/null | awk -v f="$3" '{for (i=1;i<NF;i++) if ($i==f) {print $(i+1); exit}}'
}
truth_veth() {   # truth_veth <node> <pod> : host-side interface name of the pod's eth0
    local sb nsp idx
    sb=$(docker exec "$1" crictl pods --namespace "$NS" --name "^$2\$" --state ready -q 2>/dev/null | head -1)
    [ -n "$sb" ] || return 1
    nsp=$(docker exec "$1" crictl inspectp "$sb" 2>/dev/null \
        | jq -r '.info.runtimeSpec.linux.namespaces[] | select(.type=="network") | .path // empty')
    [ -n "$nsp" ] || return 1
    idx=$(docker exec "$1" ip netns exec "$(basename "$nsp")" cat /sys/class/net/eth0/iflink 2>/dev/null) || return 1
    docker exec "$1" ip -o link 2>/dev/null | awk -F': ' -v i="$idx" '$1==i {sub(/@.*/,"",$2); print $2}'
}
get() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1; }

# Running pods that are not on their way out (an earlier verify's probe may still be terminating).
pods=$(kc -n "$NS" get pods -o json | jq -r --arg p "$probe" '.items[]
    | select(.status.phase == "Running" and .metadata.deletionTimestamp == null)
    | select((.metadata.name | startswith("probe-") | not) or .metadata.name == $p)
    | .metadata.name')
checked=0
for pod in $pods; do
    info "checking $pod"
    pj=$(kc -n "$NS" get pod "$pod" -o json)
    node=$(jq -r '.spec.nodeName' <<<"$pj")
    ip=$(jq -r '.status.podIP' <<<"$pj")
    hostnet=$(jq -r '.spec.hostNetwork // false' <<<"$pj")
    cidr=$(kc get node "$node" -o jsonpath='{.spec.podCIDR}')
    if [ "$hostnet" = true ]; then veth=none; else
        veth=$(truth_veth "$node" "$pod") || unrunnable "could not read ground truth for $pod on $node."
        [ -n "$veth" ] || unrunnable "could not find the host-side interface of $pod on $node."
    fi
    ldev=$(route_field "$node" "$ip" dev)

    out=$(timeout 60 "$SCRIPT" "$pod" "$NS" 2>/dev/null) || fail "work/inspect.sh $pod $NS exited non-zero (or took over 60s)."
    # The namespace argument defaults to m06-l02, as the contract says.
    out2=$(timeout 60 "$SCRIPT" "$pod" 2>/dev/null) || fail "work/inspect.sh $pod (namespace omitted) exited non-zero."
    [ "$out2" = "$out" ] || fail "work/inspect.sh $pod gives a different answer when the namespace is omitted."

    want() { local k=$1 v=$2 got; got=$(get "$out" "$k")
        [ "$got" = "$v" ] || fail "$pod: $k is '${got:-<missing>}', expected '$v'."; }
    want node "$node"
    want pod_ip "$ip"
    want pod_cidr "$cidr"
    want host_veth "$veth"
    want local_route_dev "$ldev"

    rnode=$(get "$out" remote_node)
    [ -n "$rnode" ] || fail "$pod: remote_node is missing."
    [ "$rnode" != "$node" ] || fail "$pod: remote_node must be a node other than the pod's own ($node)."
    printf '%s\n' $nodes | grep -qx "$rnode" || fail "$pod: remote_node '$rnode' is not a node in this cluster."
    rdev=$(route_field "$rnode" "$ip" dev)
    rvia=$(route_field "$rnode" "$ip" via); rvia=${rvia:-direct}
    want remote_route_dev "$rdev"
    want remote_route_via "$rvia"
    checked=$((checked + 1))
done

[ "$checked" -ge 7 ] || unrunnable "expected at least 7 running pods in $NS, found $checked. Run ./teardown.sh && ./setup.sh."
pass "work/inspect.sh answered correctly for $checked pods, including a fresh one on $target."
