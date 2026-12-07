#!/usr/bin/env bash
# l04 verify: every workload is fully scheduled and Ready, and placement follows the
# rules in the ticket. The node labels and the maintenance taint must still be in place.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m05-l04

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."

# 1. The node setup is policy, not the bug.
nodes=$(kc get nodes -o json)
zone_a=$(echo "$nodes" | jq -r '[.items[] | select(.metadata.labels["course.example.com/zone"] == "zone-a")] | map(.metadata.name) | join(" ")')
zone_b=$(echo "$nodes" | jq -r '[.items[] | select(.metadata.labels["course.example.com/zone"] == "zone-b")] | map(.metadata.name) | join(" ")')
ssd=$(echo "$nodes" | jq -r '[.items[] | select(.metadata.labels["course.example.com/disk"] == "ssd")] | map(.metadata.name) | join(" ")')
[ -n "$zone_a" ] && [ -n "$zone_b" ] && [ -n "$ssd" ] \
    || fail "the course.example.com/zone and /disk node labels from setup.sh are missing or changed. Don't relabel nodes: run ./teardown.sh && ./setup.sh."
tainted=$(echo "$nodes" | jq -r '[.items[] | select(any(.spec.taints[]?; .key == "course.example.com/maintenance" and .effect == "NoSchedule"))] | map(.metadata.name) | join(" ")')
[ "$tainted" = "$zone_a" ] \
    || fail "the maintenance taint must stay on the zone-a node ($zone_a) and nowhere else (now on: ${tainted:-nothing})."
all_nodes=$(echo "$nodes" | jq -r '[.items[].metadata.name] | sort | join(" ")')

# 2. Everything rolled out, nothing Pending.
for d in web:4 api:2; do
    name=${d%%:*}; want=${d##*:}
    kc -n "$NS" get deploy "$name" >/dev/null 2>&1 || fail "deployment $name is missing."
    n=$(kc -n "$NS" get deploy "$name" -o jsonpath='{.spec.replicas}')
    [ "${n:-0}" -eq "$want" ] || fail "deployment $name must run $want replicas (spec.replicas is ${n:-unset})."
    kc -n "$NS" rollout status "deploy/$name" --timeout=90s >/dev/null 2>&1 \
        || fail "deployment $name is not fully rolled out. Look at: kubectl -n $NS get pods -o wide; kubectl -n $NS describe pod <a Pending one>"
done
kc -n "$NS" get ds log-agent >/dev/null 2>&1 || fail "daemonset log-agent is missing."
kc -n "$NS" rollout status ds/log-agent --timeout=90s >/dev/null 2>&1 \
    || fail "daemonset log-agent is not fully rolled out."

pods=$(kc -n "$NS" get pods -o json | jq -c '[.items[] | select(.metadata.deletionTimestamp == null)]')
pending=$(echo "$pods" | jq -r '[.[] | select(.status.phase == "Pending") | .metadata.name] | join(" ")')
[ -z "$pending" ] || fail "pods still Pending: $pending"

on_nodes() { echo "$pods" | jq -r --arg app "$1" '[.[] | select(.metadata.labels.app == $app) | .spec.nodeName] | .[]'; }
in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }

# 3. web: 4 Ready, none on the node under maintenance, zone spread rule kept.
for n in $(on_nodes web); do
    in_list "$n" "$tainted" && fail "a web pod runs on $n, which is under maintenance. web must stay off it."
done
kc -n "$NS" get deploy web -o json \
    | jq -e '.spec.template.spec.topologySpreadConstraints[]? | select(.topologyKey == "course.example.com/zone")' >/dev/null \
    || fail "web must keep a topology spread constraint on course.example.com/zone (it's needed when zone-a returns)."

# 4. api: 2 Ready, only on SSD nodes, and still asks to be spread across nodes.
for n in $(on_nodes api); do
    in_list "$n" "$ssd" || fail "an api pod runs on $n, which is not an ssd node."
done
kc -n "$NS" get deploy api -o json | jq -e '
    .spec.template.spec as $s
    | ([$s.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[]?.topologyKey]
       + [$s.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[]?.podAffinityTerm.topologyKey]
       + [$s.topologySpreadConstraints[]?.topologyKey])
    | index("kubernetes.io/hostname") != null' >/dev/null \
    || fail "api must still ask to spread its replicas across nodes (by kubernetes.io/hostname) for when there is more than one ssd node."

# 5. log-agent: exactly one Ready pod on every node, including the one under maintenance.
ds_nodes=$(echo "$pods" | jq -r '[.[] | select(.metadata.labels.app == "log-agent") | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .spec.nodeName] | sort | join(" ")')
[ "$ds_nodes" = "$all_nodes" ] \
    || fail "log-agent must have one Ready pod on every node ($all_nodes); it has Ready pods on: ${ds_nodes:-none}."

pass "web, api and log-agent are all scheduled where the rules say, with the maintenance taint still in place"
