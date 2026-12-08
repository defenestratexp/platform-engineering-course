#!/usr/bin/env bash
# l04 verify: builds work/ offline (-mod=vendor) on a temporary copy and runs the
# operator out of cluster, through two proxies:
#     operator -> counting proxy (a few lines of Go, below) -> kubectl proxy -> API server
# so verify can see whether it writes when nothing has changed. Then:
#   1. a tenant with an explicit quota: namespace, quota, network policy, role binding,
#      registry entry, finalizer, owner references, status and Ready condition
#   2. a tenant with only a team: the CRD's defaults reach the quota
#   3. a spec change: the quota follows and observedGeneration moves
#   4. drift: two children deleted, the quota edited by hand: all repaired
#   5. an invalid quantity: Ready=False/InvalidSpec, nothing else touched, no retry loop
#   6. a quiet window: no writes at all
#   7. the operator is stopped; a tenant is deleted (the finalizer must hold it) and a
#      child of another tenant is deleted; the operator is started: cleanup completes,
#      garbage collection removes the namespace, the other tenant is repaired
#   8. the last tenant is deleted with the operator running
# It reads nothing in your source; any operator that behaves this way passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd jq
require_kube

NS=m13-l04
RES=tenantnamespaces.l04.course.example.dev
FIN=l04.course.example.dev/registry-cleanup
kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade builds offline)."
export GOTOOLCHAIN=local GOPROXY=off

T=$(mktemp -d)
KPROXY_PID=""
CPROXY_PID=""
OP_PID=""
cleanup() {
    for p in $OP_PID $CPROXY_PID $KPROXY_PID; do kill "$p" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
show() { sed 's/^/    /' "$1" | tail -n "${2:-15}" >&2; }

# ---------------------------------------------------------------- build ------------
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src" || unrunnable "cannot enter the temporary copy"
info "go build, gofmt, go vet"
GOFLAGS=-mod=vendor go build -o "$T/operator" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(find . -name '*.go' -not -path './vendor/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
GOFLAGS=-mod=vendor go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

mkdir -p "$T/cproxy" && cd "$T/cproxy" || exit 2
printf 'module countproxy\n\ngo 1.25\n' >go.mod
cat >main.go <<'GO'
// countproxy: a reverse proxy that logs "METHOD URI" for every request it forwards.
package main

import (
	"fmt"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"sync"
)

func main() {
	listen, upstream, logPath := os.Args[1], os.Args[2], os.Args[3]
	u, err := url.Parse(upstream)
	if err != nil {
		panic(err)
	}
	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		panic(err)
	}
	var mu sync.Mutex
	rp := httputil.NewSingleHostReverseProxy(u)
	rp.FlushInterval = -1 // stream watch responses straight through
	h := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		fmt.Fprintf(f, "%s %s\n", r.Method, r.URL.RequestURI())
		mu.Unlock()
		rp.ServeHTTP(w, r)
	})
	if err := http.ListenAndServe(listen, h); err != nil {
		panic(err)
	}
}
GO
GOFLAGS=-mod=mod go build -o "$T/countproxy" . >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "could not build the counting proxy."; }
cd "$T" || exit 2

# ---------------------------------------------------------------- proxies ----------
free_port() {
    local p
    for _ in $(seq 1 50); do
        p=$(( 20000 + RANDOM % 20000 ))
        check_port 127.0.0.1 "$p" || { echo "$p"; return 0; }
    done
    return 1
}
P1=$(free_port) || unrunnable "no free local port"
kubectl --context "$DRILL_KUBE_CONTEXT" proxy --address=127.0.0.1 --port="$P1" >"$T/kproxy.log" 2>&1 &
KPROXY_PID=$!
wait_for 15 check_port 127.0.0.1 "$P1" || unrunnable "kubectl proxy did not start: $(tail -1 "$T/kproxy.log")"
P2=$(free_port) || unrunnable "no free local port"
"$T/countproxy" "127.0.0.1:$P2" "http://127.0.0.1:$P1" "$T/requests.log" 2>"$T/cproxy.err" &
CPROXY_PID=$!
wait_for 15 check_port 127.0.0.1 "$P2" || unrunnable "the counting proxy did not start: $(tail -1 "$T/cproxy.err")"
cat >"$T/kubeconfig" <<YAML
apiVersion: v1
kind: Config
clusters:
- name: counted
  cluster:
    server: http://127.0.0.1:$P2
users:
- name: counted
  user: {}
contexts:
- name: counted
  context:
    cluster: counted
    user: counted
current-context: counted
YAML

start_op() {
    "$T/operator" --kubeconfig "$T/kubeconfig" --context counted --registry-namespace "$NS" >>"$T/op.log" 2>&1 &
    OP_PID=$!
}
stop_op() {
    kill -TERM "$OP_PID" 2>/dev/null
    for _ in $(seq 1 40); do kill -0 "$OP_PID" 2>/dev/null || break; sleep 0.5; done
    if kill -0 "$OP_PID" 2>/dev/null; then
        kill -KILL "$OP_PID" 2>/dev/null; OP_PID=""
        fail "the operator did not exit within 20s of SIGTERM."
    fi
    wait "$OP_PID" 2>/dev/null; OP_PID=""
}
alive() { kill -0 "$OP_PID" 2>/dev/null || { show "$T/op.log"; fail "the operator exited on its own."; }; }

# ---------------------------------------------------------------- helpers ----------
WHY="$T/why"
why() { echo "$*" >"$WHY"; return 1; }
tenant() { kc get "$RES" "$1" -o json 2>/dev/null; }
owned_by() { # owned_by OBJ_JSON UID -> controller owner reference to the tenant?
    jq -e --arg uid "$2" '[.metadata.ownerReferences[]? | select(.uid==$uid and .controller==true and .kind=="TenantNamespace")] | length == 1' <<<"$1" >/dev/null
}
registry() { kc -n "$NS" get configmap tenant-registry -o json 2>/dev/null | jq -c '.data // {}'; }

# tenant_ok NAME TEAM CPU MEMORY PODS: everything the contract asks for, for one tenant.
tenant_ok() {
    local n=$1 team=$2 cpu=$3 mem=$4 pods=$5 t uid gen o
    t=$(tenant "$n") || { why "TenantNamespace $n does not exist"; return 1; }
    uid=$(jq -r '.metadata.uid' <<<"$t"); gen=$(jq -r '.metadata.generation' <<<"$t")
    jq -e --arg f "$FIN" '.metadata.finalizers // [] | index($f)' <<<"$t" >/dev/null || { why "$n has no finalizer $FIN"; return 1; }

    o=$(kc get namespace "$n" -o json 2>/dev/null) || { why "namespace $n does not exist"; return 1; }
    [ "$(jq -r '.metadata.labels["tenant.course.example.dev/name"] // ""' <<<"$o")" = "$n" ] || { why "namespace $n lacks label tenant.course.example.dev/name=$n"; return 1; }
    [ "$(jq -r '.metadata.labels.course // ""' <<<"$o")" = platform-engineering ] || { why "namespace $n lacks label course=platform-engineering"; return 1; }
    owned_by "$o" "$uid" || { why "namespace $n has no controller owner reference to TenantNamespace $n"; return 1; }

    o=$(kc -n "$n" get resourcequota tenant-quota -o json 2>/dev/null) || { why "ResourceQuota $n/tenant-quota does not exist"; return 1; }
    local hard; hard=$(jq -cS '.spec.hard' <<<"$o")
    [ "$hard" = "$(jq -cnS --arg c "$cpu" --arg m "$mem" --arg p "$pods" '{"requests.cpu":$c,"requests.memory":$m,"pods":$p}')" ] \
        || { why "ResourceQuota $n/tenant-quota has hard $hard; want requests.cpu=$cpu requests.memory=$mem pods=$pods and nothing else"; return 1; }
    owned_by "$o" "$uid" || { why "ResourceQuota $n/tenant-quota is not controlled by the tenant"; return 1; }

    o=$(kc -n "$n" get networkpolicy default-deny -o json 2>/dev/null) || { why "NetworkPolicy $n/default-deny does not exist"; return 1; }
    jq -e '(.spec.podSelector == {}) and ((.spec.policyTypes // []) | sort == ["Egress","Ingress"]) and ((.spec.ingress // []) == []) and ((.spec.egress // []) == [])' <<<"$o" >/dev/null \
        || { why "NetworkPolicy $n/default-deny is not deny-all (every pod, Ingress and Egress, no rules): $(jq -c .spec <<<"$o")"; return 1; }
    owned_by "$o" "$uid" || { why "NetworkPolicy $n/default-deny is not controlled by the tenant"; return 1; }

    o=$(kc -n "$n" get rolebinding tenant-admins -o json 2>/dev/null) || { why "RoleBinding $n/tenant-admins does not exist"; return 1; }
    jq -e --arg g "$team" '(.roleRef.kind=="ClusterRole" and .roleRef.name=="edit") and (.subjects == [{"kind":"Group","apiGroup":"rbac.authorization.k8s.io","name":$g}])' <<<"$o" >/dev/null \
        || { why "RoleBinding $n/tenant-admins should bind ClusterRole edit to exactly the Group $team: $(jq -c '{roleRef,subjects}' <<<"$o")"; return 1; }
    owned_by "$o" "$uid" || { why "RoleBinding $n/tenant-admins is not controlled by the tenant"; return 1; }

    [ "$(registry | jq -r --arg n "$n" '.[$n] // ""')" = "$team" ] || { why "the registry has no entry $n=$team: $(registry)"; return 1; }
    [ "$(registry | jq -r '.["legacy-tenant"] // ""')" = ops ] || { why "the registry's existing entry legacy-tenant=ops was lost: $(registry)"; return 1; }

    jq -e --arg n "$n" --argjson g "$gen" '.status.namespace == $n and .status.observedGeneration == $g and
        ([.status.conditions[]? | select(.type=="Ready" and .status=="True" and .reason=="Reconciled" and .observedGeneration==$g)] | length == 1)' <<<"$t" >/dev/null \
        || { why "status of $n should have namespace=$n, observedGeneration=$gen and condition Ready=True reason Reconciled observedGeneration=$gen: $(jq -c '.status // {}' <<<"$t")"; return 1; }
    return 0
}
expect() { # expect SECONDS WHAT CHECK...
    local secs=$1 what=$2; shift 2
    alive
    : >"$WHY"
    wait_for "$secs" "$@" && return 0
    "$@" >/dev/null 2>&1   # once more, for a current reason
    show "$T/op.log" 8
    fail "$what: $(cat "$WHY")"
}
mk() { # mk NAME SPEC_JSON
    printf '{"apiVersion":"l04.course.example.dev/v1alpha1","kind":"TenantNamespace","metadata":{"name":"%s"},"spec":%s}' "$1" "$2" \
        | kc create -f - >/dev/null 2>"$T/err" || { show "$T/err"; unrunnable "could not create TenantNamespace $1"; }
}
gone() { ! kc get "$@" >/dev/null 2>&1; }
mark() { wc -l <"$T/requests.log" 2>/dev/null || echo 0; }

# ---------------------------------------------------------------- reset ------------
info "resetting: removing old tenants, re-applying the CRD and the registry"
for o in $(kc get "$RES" -o name 2>/dev/null); do
    kc patch "$o" --type merge -p '{"metadata":{"finalizers":null}}' >/dev/null 2>&1
    kc delete "$o" --wait=false >/dev/null 2>&1
done
old=$(kc get namespaces -o name | grep '^namespace/m13-l04-' || true)
[ -z "$old" ] || kc delete $old --wait=true --timeout=120s >/dev/null 2>&1 || unrunnable "old tenant namespaces did not go away"
kc apply --server-side --force-conflicts -f "$DRILL_DIR/manifests/crd.yaml" >/dev/null || unrunnable "could not apply manifests/crd.yaml"
kc wait --for=condition=Established "crd/$RES" --timeout=30s >/dev/null || unrunnable "the CRD is not Established"
kc -n "$NS" delete configmap tenant-registry --ignore-not-found >/dev/null
kc -n "$NS" create configmap tenant-registry --from-literal=legacy-tenant=ops >/dev/null
kc -n "$NS" label configmap tenant-registry course=platform-engineering >/dev/null

A=m13-l04-alpha
B=m13-l04-beta
start_op

info "step 1: a tenant with an explicit quota"
mk "$A" '{"team":"team-alpha","quota":{"cpu":"2","memory":"4Gi","pods":20}}'
expect 40 "tenant $A was not reconciled within 40s" tenant_ok "$A" team-alpha 2 4Gi 20

info "step 2: a tenant with only a team (the CRD's defaults)"
mk "$B" '{"team":"team-beta"}'
expect 30 "tenant $B was not reconciled within 30s" tenant_ok "$B" team-beta 1 1Gi 10

info "step 3: a spec change"
kc patch "$RES" "$A" --type merge -p '{"spec":{"quota":{"cpu":"3","pods":30}}}' >/dev/null
expect 20 "after raising $A's quota, the quota or the status did not follow" tenant_ok "$A" team-alpha 3 4Gi 30

info "step 4: drift"
kc -n "$A" delete networkpolicy default-deny >/dev/null
kc -n "$A" delete rolebinding tenant-admins >/dev/null
kc -n "$A" patch resourcequota tenant-quota --type merge -p '{"spec":{"hard":{"pods":"999"}}}' >/dev/null
expect 20 "drift in $A (deleted NetworkPolicy and RoleBinding, quota edited by hand) was not repaired within 20s" tenant_ok "$A" team-alpha 3 4Gi 30

info "step 5: an invalid quantity"
kc patch "$RES" "$B" --type merge -p '{"spec":{"quota":{"cpu":"lots"}}}' >/dev/null
invalid_ok() {
    local t gen
    t=$(tenant "$B") || { why "$B vanished"; return 1; }
    gen=$(jq -r '.metadata.generation' <<<"$t")
    jq -e --argjson g "$gen" '.status.observedGeneration == $g and
        ([.status.conditions[]? | select(.type=="Ready" and .status=="False" and .reason=="InvalidSpec" and .observedGeneration==$g and (.message // "" | test("cpu")))] | length == 1)' <<<"$t" >/dev/null \
        || { why "status should have observedGeneration=$gen and Ready=False, reason InvalidSpec, observedGeneration=$gen, a message naming cpu: $(jq -c '.status // {}' <<<"$t")"; return 1; }
    [ "$(kc -n "$B" get resourcequota tenant-quota -o jsonpath='{.spec.hard.requests\.cpu}')" = 1 ] \
        || { why "the quota in $B changed although the spec is invalid"; return 1; }
}
expect 20 "an invalid quota.cpu was not reported" invalid_ok

info "step 6: a quiet window (12s, one tenant still invalid)"
sleep 3
from=$(mark)
sleep 12
alive
tail -n +"$((from + 1))" "$T/requests.log" >"$T/window.log"
writes=$(grep -cE '^(POST|PUT|PATCH|DELETE) ' "$T/window.log" || true)
reads=$(grep -E '^GET ' "$T/window.log" | grep -vc 'watch=true' || true)
if [ "$writes" -gt 0 ]; then
    grep -E '^(POST|PUT|PATCH|DELETE) ' "$T/window.log" | sort | uniq -c | sort -rn | head -5 | sed 's/^/    /' >&2
    fail "nothing changed for 12s, but the operator sent $writes write(s). Write only when something differs, and don't retry a spec that cannot work."
fi
[ "$reads" -le 3 ] || { grep -E '^GET ' "$T/window.log" | grep -v 'watch=true' | sort | uniq -c | sort -rn | head -5 | sed 's/^/    /' >&2; fail "nothing changed for 12s, but the operator made $reads direct GET/list requests. Is something polling?"; }
kc patch "$RES" "$B" --type merge -p '{"spec":{"quota":{"cpu":"500m"}}}' >/dev/null
expect 20 "after fixing $B's quota.cpu to 500m, it did not become Ready" tenant_ok "$B" team-beta 500m 1Gi 10

info "step 7: delete a tenant while the operator is down, then restart it"
stop_op
kc delete "$RES" "$A" --wait=false >/dev/null
kc -n "$B" delete resourcequota tenant-quota >/dev/null
sleep 4
t=$(tenant "$A") || fail "$A disappeared at once while the operator was stopped: it had no finalizer holding it for cleanup."
jq -e '.metadata.deletionTimestamp' <<<"$t" >/dev/null || fail "$A has no deletionTimestamp after kubectl delete."
[ "$(registry | jq -r --arg n "$A" '.[$n] // ""')" = team-alpha ] || fail "the registry entry for $A went away with the operator stopped; only the operator should remove it."
start_op
alpha_cleaned() {
    gone "$RES" "$A" || { why "$A is still there (finalizers: $(tenant "$A" | jq -c '.metadata.finalizers'))"; return 1; }
    [ "$(registry | jq -r --arg n "$A" 'has($n)')" = false ] || { why "the registry still lists $A: $(registry)"; return 1; }
    [ "$(registry | jq -r '.["legacy-tenant"] // ""')" = ops ] || { why "cleanup removed other registry entries: $(registry)"; return 1; }
}
expect 30 "after the restart, deleting $A did not complete" alpha_cleaned
expect 30 "after the restart, $B's deleted quota was not restored" tenant_ok "$B" team-beta 500m 1Gi 10
wait_for 120 gone namespace "$A" || fail "namespace $A still exists 2 minutes after its TenantNamespace was deleted. Is it owned (controller reference) by the tenant, so garbage collection removes it?"

info "step 8: delete the last tenant with the operator running"
kc delete "$RES" "$B" --wait=false >/dev/null
beta_cleaned() {
    gone "$RES" "$B" || { why "$B is still there (finalizers: $(tenant "$B" | jq -c '.metadata.finalizers'))"; return 1; }
    [ "$(registry)" = '{"legacy-tenant":"ops"}' ] || { why "the registry should be back to just legacy-tenant=ops: $(registry)"; return 1; }
}
expect 30 "deleting $B did not complete" beta_cleaned
wait_for 120 gone namespace "$B" || fail "namespace $B still exists 2 minutes after its TenantNamespace was deleted."
stop_op

pass "the operator builds tenants, follows spec changes, repairs drift, refuses bad specs quietly, and cleans up through its finalizer, across a restart."
