#!/usr/bin/env bash
# l06 verify: checks that orders runs chart 2.0.0, upgraded in place, from the outside:
# the release, the Deployment's identity, what clients reach through the Service they use,
# the live BackupPolicy, and where the database password comes from.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
require_cmd jq
require_cmd base64
NS=m23-l06
REL=orders
hc() { helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" "$@"; }
kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
[ -s "$DRILL_DIR/.state/deployment-uid" ] || unrunnable ".state/deployment-uid is missing. ./teardown.sh && ./setup.sh"
DRAFT_PW='orders-pw-2026!'

# ---- the release ----------------------------------------------------------------------------
hist=$(hc history "$REL" --max 1000 -o json 2>/dev/null) || fail "release $REL has no history in $NS. Was it uninstalled? ./teardown.sh && ./setup.sh"
first=$(jq -r '.[] | select(.revision == 1) | .chart' <<<"$hist")
[ "$first" = orders-1.0.0 ] || fail "revision 1 of $REL is '${first:-missing}', not the original orders-1.0.0 install: the release was reinstalled. The ticket says upgrade in place."
st=$(hc status "$REL" -o json | jq -r '.info.status')
[ "$st" = deployed ] || fail "release $REL is '$st'. The last operation didn't succeed: helm history $REL -n $NS."
chart=$(hc list -o json | jq -r --arg r "$REL" '.[] | select(.name == $r) | .chart')
[ "$chart" = orders-2.0.0 ] || fail "release $REL runs chart '$chart'; the ticket is to ship orders-2.0.0."

# ---- no downtime: the same Deployment, rolled, not replaced ----------------------------------
uid=$(kc -n "$NS" get deploy "$REL" -o jsonpath='{.metadata.uid}' 2>/dev/null)
[ "$uid" = "$(cat "$DRILL_DIR/.state/deployment-uid")" ] \
    || fail "Deployment $REL is not the one that was running before (different UID): it was deleted and recreated, which takes every pod down at once. ./teardown.sh && ./setup.sh to try again."
kc -n "$NS" rollout status deploy/"$REL" --timeout=90s >/dev/null 2>&1 || fail "Deployment $REL is not rolled out."

# ---- clients use Service "orders" -------------------------------------------------------------
kc -n "$NS" get svc orders >/dev/null 2>&1 || fail "Service orders is gone. Other teams call http://orders.$NS; renaming it broke them."
body=$(kc get --raw "/api/v1/namespaces/$NS/services/http:orders:80/proxy/" 2>/dev/null)
grep -q "orders 2.0" <<<"$body" || fail "http://orders.$NS answers '$(tr -d '\n' <<<"$body" | head -c 60)', not orders 2.0."

# ---- the new BackupPolicy field reached the cluster --------------------------------------------
rd=$(kc -n "$NS" get backuppolicies.ops.m23-l06.example.com orders-nightly -o jsonpath='{.spec.retentionDays}' 2>/dev/null)
[ "$rd" = 30 ] || fail "the live BackupPolicy orders-nightly has retentionDays '${rd:-unset}', want 30. Compare what helm rendered (helm get manifest) with what the API server kept (kubectl get -o yaml)."

# ---- the password: from the platform's Secret, nowhere in the release ---------------------------
real=$(kc -n "$NS" get secret orders-db -o jsonpath='{.data.password}' 2>/dev/null | base64 -d)
[ -n "$real" ] || fail "Secret orders-db is gone or empty. It belongs to the secret sync, not the chart. ./teardown.sh && ./setup.sh"
owner=$(kc -n "$NS" get secret orders-db -o jsonpath='{.metadata.annotations.meta\.helm\.sh/release-name}')
[ -z "$owner" ] || fail "Secret orders-db is now owned by Helm release '$owner'. The secret sync owns it; an uninstall would delete it."
pod=$(kc -n "$NS" get pods -l app.kubernetes.io/instance="$REL" --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')
[ -n "$pod" ] || fail "no running orders pod."
got=$(kc -n "$NS" exec "$pod" -c web -- printenv DB_PASSWORD 2>/dev/null)
[ "$got" = "$real" ] || fail "the orders pod's DB_PASSWORD is not the value in Secret orders-db."
for what in "get values --all" "get manifest"; do
    # shellcheck disable=SC2086
    out=$(hc $what "$REL" 2>/dev/null)
    if grep -qF -- "$DRAFT_PW" <<<"$out" || grep -qF -- "$real" <<<"$out"; then
        fail "a database password is in the release ('helm $what $REL' shows it). Release records are readable by anyone who can read Secrets in $NS, and values files live in Git."
    fi
done

pass "orders runs chart 2.0.0, upgraded in place without replacing the Deployment; clients reach 2.0 on Service orders; retentionDays is live; the password comes only from orders-db"
