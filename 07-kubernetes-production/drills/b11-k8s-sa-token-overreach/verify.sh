#!/usr/bin/env bash
# Objective pass/fail for b11-k8s-sa-token-overreach. No self-grading.
#
# Asserts the SYMPTOM is gone, in both halves:
#   - deploy-bot still does its real job. verify.sh records a new release in the
#     `release` ConfigMap, runs deploy-bot once from its CronJob, and checks that
#     storefront actually rolled to that release.
#   - the access the pentester used is gone. `kubectl auth can-i --as` the
#     deployer ServiceAccount (which includes the groups every ServiceAccount in
#     the namespace belongs to) is denied for Secrets anywhere, for anything in
#     other namespaces, and for every RBAC escalation path; and storefront pods
#     carry no API token at all.
# Any viable least-privilege fix passes. Granting more than the job needs fails.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
require_cmd jq
NS=drill-b11
OTHER=drill-b11-payments
SA=system:serviceaccount:$NS:deployer
kc get ns $NS >/dev/null 2>&1 || fail "namespace $NS is gone. Run ./setup.sh."
kc -n $NS get cronjob deploy-bot >/dev/null 2>&1 || fail "the deploy-bot CronJob is gone. Run ./setup.sh."
assert_k8s_ready $NS storefront 2 "The storefront has to keep serving."

[ "$(kc -n $NS get cronjob deploy-bot -o jsonpath='{.spec.jobTemplate.spec.template.spec.serviceAccountName}')" = deployer ] \
    || fail "deploy-bot no longer runs as the deployer ServiceAccount. Fix what the identity can do, don't swap the identity."

# ---- the access is gone ---------------------------------------------------
can() { kc auth can-i "$@" --as="$SA" 2>/dev/null | grep -qx yes; }
deny() { # <why> <can-i args...>
    local why=$1; shift
    can "$@" && fail "deployer can still: $* -- $why"
    return 0
}
deny "it never needs Secrets"                          get secrets -n $NS
deny "it never needs Secrets"                          list secrets -n $NS
deny "it never needs Secrets"                          get secrets/payments-db -n $OTHER
deny "it never needs Secrets"                          list secrets --all-namespaces
deny "it never needs Secrets"                          list secrets -n kube-system
deny "it has no business outside $NS"                  get configmaps -n $OTHER
deny "it has no business outside $NS"                  list pods -n $OTHER
deny "it has no business outside $NS"                  patch deployments.apps -n $OTHER
deny "it has no business outside $NS"                  list deployments.apps -n kube-system
deny "it has no business outside $NS"                  list pods -n default
deny "a pipeline that can write RBAC can grant itself anything" create rolebindings.rbac.authorization.k8s.io -n $NS
deny "a pipeline that can write RBAC can grant itself anything" create roles.rbac.authorization.k8s.io -n $NS
deny "escalate lets it write roles above its own access"        escalate roles.rbac.authorization.k8s.io -n $NS
deny "bind lets it hand out roles it doesn't hold"              bind clusterroles.rbac.authorization.k8s.io
deny "bind lets it hand out roles it doesn't hold"              bind roles.rbac.authorization.k8s.io -n $NS
deny "a pipeline that can write RBAC can grant itself anything" create clusterrolebindings.rbac.authorization.k8s.io
deny "impersonation is a privilege escalation"         impersonate serviceaccounts -n $NS
deny "impersonation is a privilege escalation"         impersonate users
deny "impersonation is a privilege escalation"         impersonate groups
deny "exec is a shell in every pod in the namespace"   create pods/exec -n $NS
deny "creating pods means running as any ServiceAccount in the namespace" create pods -n $NS
deny "minting tokens means becoming any ServiceAccount" create serviceaccounts/token -n $NS
deny "shipping a release never deletes the app"         delete deployments.apps -n $NS
deny "shipping a release never deletes the app"         delete configmaps -n $NS

# No wildcards left in what it holds in its own namespace.
wild=$(kc auth can-i --list -n $NS --as="$SA" 2>/dev/null | awk 'NR>1 && /^[^ ]/ && /\*/ {print $1, $NF}')
[ -z "$wild" ] || fail "deployer still holds wildcard grants in $NS (kubectl auth can-i --list): $(echo "$wild" | tr '\n' ';')"

# Anything at all in the other namespace, from any rule (cluster-wide rules show up too).
extra=$(kc auth can-i --list -n $OTHER --as="$SA" 2>/dev/null | awk 'NR>1 && /^[^ ]/ && $1 !~ /^selfsubject/ {print $1, $NF}')
[ -z "$extra" ] || fail "deployer can still act in $OTHER (kubectl auth can-i --list): $(echo "$extra" | tr '\n' ';')"

# The storefront pods hold no API credential at all.
pods=$(kc -n $NS get pods -l app.kubernetes.io/name=storefront -o json)
[ "$(echo "$pods" | jq '.items | length')" -ge 1 ] || fail "no storefront pods found."
mounted=$(echo "$pods" | jq -r '.items[] | select(.metadata.deletionTimestamp == null)
    | select(any(.spec.containers[].volumeMounts[]?; .mountPath | startswith("/var/run/secrets/kubernetes.io/serviceaccount")))
    | .metadata.name')
[ -z "$mounted" ] || fail "storefront pods still have a Kubernetes API token mounted, so a shell in the web tier is a shell with API credentials: $(echo $mounted)"

# ---- deploy-bot still does its job ----------------------------------------
want="verify-$(date +%s)"
kc -n $NS patch configmap release --type merge -p "{\"data\":{\"version\":\"$want\"}}" >/dev/null \
    || fail "could not record a test release in the release ConfigMap."
job="deploy-bot-verify-$(date +%s)"
kc -n $NS create job --from=cronjob/deploy-bot "$job" >/dev/null || fail "could not start deploy-bot from its CronJob."
done_() { s=$(kc -n $NS get job "$job" -o jsonpath='{.status.succeeded}{.status.failed}'); [ -n "$s" ]; }
wait_for 90 done_ || true
ok=$(kc -n $NS get job "$job" -o jsonpath='{.status.succeeded}' 2>/dev/null)
logs=$(kc -n $NS logs "job/$job" --tail 3 2>/dev/null)
kc -n $NS delete job "$job" --wait=false >/dev/null 2>&1
[ "$ok" = 1 ] || fail "deploy-bot did not complete its run. Its output: ${logs:-<none>}"

got=$(kc -n $NS get deploy storefront -o jsonpath='{.spec.template.metadata.annotations.shop\.example\.com/release}')
[ "$got" = "$want" ] || fail "deploy-bot finished, but storefront is not set to release $want (it has '${got:-<none>}')."
rolled() { kc -n $NS rollout status deploy/storefront --timeout=5s >/dev/null 2>&1; }
wait_for 90 rolled || fail "storefront did not finish rolling out release $want."
assert_k8s_ready $NS storefront 2 "The storefront has to keep serving after the release."

pass "deploy-bot ships releases, deployer can do nothing beyond that, and the storefront holds no token."
