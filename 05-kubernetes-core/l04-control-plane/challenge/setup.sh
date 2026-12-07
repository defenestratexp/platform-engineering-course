#!/usr/bin/env bash
# l04 setup: labels both nodes, taints the zone-a node for "maintenance", and applies
# the workloads in namespace m05-l04. teardown.sh removes all of it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq

NS=m05-l04
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi

nodes=$(kc get nodes -o json)
[ "$(echo "$nodes" | jq '.items | length')" -eq 2 ] \
    || unrunnable "this challenge needs exactly 2 nodes (k3d cluster create practice --agents 1)."
if echo "$nodes" | jq -e '.items[] | .metadata.labels | keys[] | select(startswith("course.example.com/"))' >/dev/null; then
    unrunnable "a node already has course.example.com/ labels. Run ./teardown.sh first."
fi
# zone-a = the control-plane node, zone-b = the other one.
A=$(echo "$nodes" | jq -r '[.items[] | select(.metadata.labels["node-role.kubernetes.io/control-plane"] != null)][0].metadata.name')
B=$(echo "$nodes" | jq -r --arg a "$A" '[.items[] | select(.metadata.name != $a)][0].metadata.name')
[ -n "$A" ] && [ "$A" != null ] && [ -n "$B" ] && [ "$B" != null ] \
    || unrunnable "could not tell the control-plane node from the agent node."

kc label node "$A" course.example.com/zone=zone-a course.example.com/disk=hdd
kc label node "$B" course.example.com/zone=zone-b course.example.com/disk=ssd
kc taint node "$A" course.example.com/maintenance=true:NoSchedule

kc create namespace "$NS"
kc -n "$NS" apply -f "$DRILL_DIR/manifests/workloads.yaml"
echo
echo "Nodes: $A (zone-a, hdd, tainted for maintenance), $B (zone-b, ssd)."
echo "Starting state is up. Read README.md for the ticket. Run ./teardown.sh when done:"
echo "it removes the node labels and the taint, which affect the whole cluster."
