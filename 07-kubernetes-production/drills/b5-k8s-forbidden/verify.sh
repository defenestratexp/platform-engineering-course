#!/usr/bin/env bash
# Objective pass/fail for b5-k8s-forbidden. No self-grading.
#
# Asserts the SYMPTOM is gone: release-bot's own requests succeed, which is
# checked both with `kubectl auth can-i` as the ServiceAccount and from the bot's
# live log. Any viable fix to the RBAC passes.
#
# It also asserts the grant stayed least-privilege, because the quick "fix" in
# the ticket (bind it to cluster-admin, or a ClusterRole) makes the 403 go away
# by handing a chat bot the whole cluster. The bot must not be able to change
# deployments, read Secrets, or read anything outside its own namespace.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b5
SA=system:serviceaccount:$NS:release-bot
assert_k8s_ready $NS release-bot 1 "Run ./setup.sh if the environment is gone."

[ "$(kc -n $NS get deploy release-bot -o jsonpath='{.spec.template.spec.serviceAccountName}')" = release-bot ] \
    || fail "release-bot no longer runs as the release-bot ServiceAccount. Fix its permissions, don't swap its identity."

can() { kc auth can-i "$@" --as="$SA" 2>/dev/null | grep -qx yes; }

can list deployments.apps -n $NS || fail "the release-bot ServiceAccount still cannot list deployments in $NS (kubectl auth can-i says no)."
can watch deployments.apps -n $NS || fail "release-bot can list deployments but not watch them."

can delete deployments.apps -n $NS && fail "release-bot can now DELETE deployments. It only needs to read them."
can patch deployments.apps -n $NS && fail "release-bot can now PATCH deployments. It only needs to read them."
can get secrets -n $NS && fail "release-bot can now read Secrets in $NS. It never needed that."
can list deployments.apps -n kube-system && fail "release-bot can read deployments in kube-system. Its grant should stop at its own namespace."
can list deployments.apps --all-namespaces && fail "release-bot can list deployments cluster-wide. Its grant should stop at its own namespace."

bot_ok() { kc -n $NS logs deploy/release-bot --tail 1 2>/dev/null | grep -q 'release-bot: ok'; }
wait_for 45 bot_ok || fail "release-bot's latest log line is still not a successful poll: $(kc -n $NS logs deploy/release-bot --tail 1 2>/dev/null)"
pass "release-bot reads deployments in $NS, and can do nothing more than that."
