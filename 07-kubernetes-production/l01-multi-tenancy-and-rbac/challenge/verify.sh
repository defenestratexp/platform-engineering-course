#!/usr/bin/env bash
# l01 verify: checks the tenant access model from the outside, with
# `kubectl auth can-i --as/--as-group` (SubjectAccessReview) for every row of the
# contract, server-side dry-run creates for the RoleBinding escalation rules, and
# dry-run creates for the per-tenant guardrails. Every required allow AND every
# required deny must hold. How you write the RBAC is up to you.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq

P=m07-l01-payments
S=m07-l01-search
for ns in $P $S; do
    kc get namespace "$ns" >/dev/null 2>&1 || fail "namespace $ns does not exist. Run ./setup.sh first."
done

FAILS=()
# check <yes|no> <user> <group or -> <can-i args...>
check() {
    local want=$1 user=$2 group=$3; shift 3
    local as=(--as="$user")
    [ "$group" = - ] || as+=(--as-group="$group")
    local got
    got=$(kc auth can-i "$@" "${as[@]}" 2>/dev/null | tail -1)
    [ "$got" = yes ] || got=no
    if [ "$got" != "$want" ]; then
        local who=$user; [ "$group" = - ] || who="$user ($group)"
        FAILS+=("$who: 'can-i $*' is $got, must be $want")
    fi
}

# ---- payments developers --------------------------------------------------------
D=(pat payments-devs)
for a in "list pods" "get pods/log" "list events" "create deployments.apps" "patch deployments.apps" \
         "delete services" "create configmaps" "create horizontalpodautoscalers.autoscaling"; do
    check yes "${D[@]}" $a -n $P
done
for a in "get secrets" "list secrets" "create pods/exec" "create pods" "impersonate serviceaccounts" \
         "create rolebindings.rbac.authorization.k8s.io" "update resourcequotas" "delete limitranges"; do
    check no "${D[@]}" $a -n $P
done
check no "${D[@]}" list pods -n $S
check no "${D[@]}" list secrets --all-namespaces

# ---- search developers ----------------------------------------------------------
D=(sam search-devs)
for a in "list pods" "create deployments.apps" "create horizontalpodautoscalers.autoscaling"; do
    check yes "${D[@]}" $a -n $S
done
check no "${D[@]}" get secrets -n $S
check no "${D[@]}" list pods -n $P
check no "${D[@]}" get deployments.apps -n $P

# ---- payments leads -------------------------------------------------------------
L=(lee payments-leads)
for a in "create deployments.apps" "create rolebindings.rbac.authorization.k8s.io" \
         "delete rolebindings.rbac.authorization.k8s.io"; do
    check yes "${L[@]}" $a -n $P
done
for a in "get secrets" "list secrets" "escalate roles.rbac.authorization.k8s.io" \
         "create roles.rbac.authorization.k8s.io"; do
    check no "${L[@]}" $a -n $P
done
check no "${L[@]}" escalate clusterroles.rbac.authorization.k8s.io
check no "${L[@]}" create rolebindings.rbac.authorization.k8s.io -n $S

# A lead can put a teammate on the developer role, and nothing bigger. These are real
# (dry-run) creates, so the API server's bind/escalate check runs.
rb() { # <want ok|deny> <clusterrole>
    local out rc
    out=$(kc -n $P create rolebinding "verify-$2" --clusterrole="$2" --group=payments-devs \
          --as=lee --as-group=payments-leads --dry-run=server -o name 2>&1); rc=$?
    if [ "$1" = ok ] && [ $rc -ne 0 ]; then
        FAILS+=("lee (payments-leads) could not bind the developer role in $P: $out")
    elif [ "$1" = deny ] && [ $rc -eq 0 ]; then
        FAILS+=("lee (payments-leads) was allowed to bind ClusterRole '$2' in $P: that hands out more than the lead holds")
    fi
}
rb ok m07-l01-tenant-dev
rb deny admin
rb deny edit
rb deny cluster-admin

# ---- platform on-call -----------------------------------------------------------
O=(olu platform-oncall)
check yes "${O[@]}" list pods --all-namespaces
check yes "${O[@]}" get deployments.apps -n $P
check yes "${O[@]}" list events -n $S
check yes "${O[@]}" list nodes
check yes "${O[@]}" impersonate users/m07-l01-breakglass
for a in "list secrets --all-namespaces" "get secrets -n $P" "get secrets/payments-db -n $P" \
         "list secrets -n kube-system" "delete pods -n $P" "create deployments.apps -n $S" \
         "impersonate users/admin" "impersonate users/lee" "impersonate groups/system:masters" \
         "impersonate serviceaccounts -n $P" "impersonate serviceaccounts -n kube-system"; do
    check no "${O[@]}" $a
done

# ---- break-glass identity ---------------------------------------------------------
B=(m07-l01-breakglass -)
check yes "${B[@]}" delete pods -n $P
check yes "${B[@]}" get secrets -n $S
check yes "${B[@]}" create rolebindings.rbac.authorization.k8s.io -n $P
check no  "${B[@]}" list secrets -n kube-system
check no  "${B[@]}" list pods -n default
check no  "${B[@]}" delete nodes
check no  "${B[@]}" create clusterrolebindings.rbac.authorization.k8s.io

# ---- anyone else ------------------------------------------------------------------
check no someone-else - list pods -n $P
check no someone-else - list pods -n $S

# ---- per-tenant guardrails --------------------------------------------------------
for ns in $P $S; do
    out=$(kc -n "$ns" create service loadbalancer verify-lb --tcp=80:80 --dry-run=server -o name 2>&1) \
        && FAILS+=("a LoadBalancer Service is allowed in $ns; tenants may not create them")
    pods=$(kc -n "$ns" get resourcequota -o json | jq '[.items[].spec.hard.pods // empty | tonumber] | min // 0')
    { [ "$pods" -ge 1 ] && [ "$pods" -le 20 ]; } \
        || FAILS+=("$ns has no ResourceQuota capping pods at 20 or fewer")
    mem=$(kc -n "$ns" run verify-defaults --image=busybox:1.36.1 --restart=Never --dry-run=server -o json -- true 2>/dev/null \
          | jq -r '.spec.containers[0].resources.limits.memory // empty')
    [ -n "$mem" ] || FAILS+=("a container with no resources gets no default limits in $ns")
done

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} check(s) of the tenant access model failed (above)."
fi
pass "every allow and deny in the tenant access model holds, and both tenants have their guardrails"
