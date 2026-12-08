#!/usr/bin/env bash
# l05 verify: a restore drill. Records what notes looks like now, runs your
# work/backup.sh, then CHANGES the live service (config, credential and data), so only a
# real backup can bring back the recorded state. Runs your work/restore.sh twice into a
# fresh namespace and checks the restored service from the outside: it serves the
# backed-up data through its Service, has the backed-up config and credential, runs as its
# own identity with its permissions, and carries no copied-over runtime objects. Finally
# puts the live service back as it was. Takes 1-3 minutes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
SRC=m07-l05
DST=m07-l05-restore
WORK="$DRILL_DIR/work"
export KUBE_CONTEXT="$DRILL_KUBE_CONTEXT"

kc get namespace "$SRC" >/dev/null 2>&1 || fail "namespace $SRC does not exist. Run ./setup.sh first."
for s in backup.sh restore.sh; do
    [ -x "$WORK/$s" ] || fail "work/$s is missing or not executable."
done
assert_k8s_ready "$SRC" notes 1 "the live service must be running before a backup."

# ---- record the state the backup must capture ----------------------------------------
cm_val()  { kc -n "$1" get configmap notes-config -o jsonpath='{.data.GREETING}' 2>/dev/null; }
tok_val() { kc -n "$1" get secret notes-token -o jsonpath='{.data.token}' 2>/dev/null | base64 -d 2>/dev/null; }
file_val() { kc -n "$1" exec deploy/notes -- cat "/data/$2" 2>/dev/null; }
W_GREETING=$(cm_val $SRC); W_TOKEN=$(tok_val $SRC)
W_INDEX=$(file_val $SRC index.html); W_ARCHIVE=$(file_val $SRC archive/2026-q3.txt)
[ -n "$W_GREETING" ] && [ -n "$W_TOKEN" ] && [ -n "$W_INDEX" ] && [ -n "$W_ARCHIVE" ] \
    || fail "the live notes service is missing its config, token or data. Run ./teardown.sh && ./setup.sh."

BK=$(mktemp -d)
restore_live() {
    kc -n $SRC patch configmap notes-config --type merge -p "{\"data\":{\"GREETING\":\"$W_GREETING\"}}" >/dev/null 2>&1
    kc -n $SRC create secret generic notes-token --from-literal=token="$W_TOKEN" --dry-run=client -o yaml \
        | kc apply -f - >/dev/null 2>&1
    kc -n $SRC exec deploy/notes -- sh -c "printf '%s\n' '$W_INDEX' > /data/index.html; printf '%s\n' '$W_ARCHIVE' > /data/archive/2026-q3.txt" >/dev/null 2>&1
    rm -rf "$BK"
}
trap restore_live EXIT

info "running work/backup.sh $SRC <dir> ..."
"$WORK/backup.sh" "$SRC" "$BK" || fail "work/backup.sh exited non-zero."
[ -n "$(ls -A "$BK")" ] || fail "work/backup.sh wrote nothing into the backup directory."

# ---- the world moves on after the backup ------------------------------------------------
kc -n $SRC patch configmap notes-config --type merge -p '{"data":{"GREETING":"changed after the backup"}}' >/dev/null
kc -n $SRC create secret generic notes-token --from-literal=token="changed-after-backup" --dry-run=client -o yaml \
    | kc apply -f - >/dev/null 2>&1
kc -n $SRC exec deploy/notes -- sh -c 'echo changed-after-backup > /data/index.html; echo changed-after-backup > /data/archive/2026-q3.txt'

# ---- restore, twice ---------------------------------------------------------------------
kc delete namespace $DST --ignore-not-found --wait=true >/dev/null 2>&1
info "running work/restore.sh <dir> $DST ..."
"$WORK/restore.sh" "$BK" "$DST" || fail "work/restore.sh exited non-zero on the first run."
info "running it again (a restore must be safe to repeat) ..."
"$WORK/restore.sh" "$BK" "$DST" || fail "work/restore.sh exited non-zero when run a second time."

kc -n $DST get deploy notes >/dev/null 2>&1 || fail "there is no Deployment notes in $DST after the restore."
kc -n $DST rollout status deploy/notes --timeout=180s >/dev/null 2>&1 \
    || fail "the restored notes Deployment never finished rolling out. Look at: kubectl -n $DST describe deploy,rs,pod,pvc"

FAILS=()
[ "$(cm_val $DST)" = "$W_GREETING" ] || FAILS+=("restored ConfigMap notes-config has GREETING='$(cm_val $DST)', not the backed-up value")
[ "$(tok_val $DST)" = "$W_TOKEN" ]   || FAILS+=("restored Secret notes-token does not hold the backed-up token")
[ "$(file_val $DST index.html)" = "$W_INDEX" ] || FAILS+=("the restored volume's index.html is not the backed-up data")
[ "$(file_val $DST archive/2026-q3.txt)" = "$W_ARCHIVE" ] || FAILS+=("the restored volume's archive/2026-q3.txt is missing or not the backed-up data")
via_svc=$(kc -n $DST exec deploy/notes -- wget -q -T 5 -O- http://notes/index.html 2>/dev/null)
[ "$via_svc" = "$W_INDEX" ] || FAILS+=("http://notes/index.html, from inside $DST, does not serve the backed-up page (Service, endpoints or data)")

pod=$(kc -n $DST get pods -l app=notes -o json | jq -c '[.items[] | select(.metadata.deletionTimestamp == null)]')
sa=$(jq -r '.[0].spec.serviceAccountName // empty' <<<"$pod")
[ "$sa" = notes ] || FAILS+=("the restored pod runs as ServiceAccount '${sa:-?}', not notes")
[ "$(kc auth can-i get configmaps -n $DST --as=system:serviceaccount:$DST:notes 2>/dev/null)" = yes ] \
    || FAILS+=("ServiceAccount notes in $DST can't read ConfigMaps in $DST: its permissions weren't restored for the new namespace")
stale=$(kc -n $DST get rolebindings -o json | jq -r --arg src "$SRC" \
    '.items[] | select(any(.subjects[]?; .namespace == $src)) | .metadata.name')
[ -z "$stale" ] || FAILS+=("RoleBinding(s) in $DST still grant to subjects in $SRC: $stale")

rs=$(kc -n $DST get rs -o json | jq '[.items[] | select(.spec.replicas > 0)] | length')
[ "$rs" -eq 1 ] || FAILS+=("$DST has $rs active ReplicaSets; a restore should let the Deployment create its own")
bare=$(kc -n $DST get pods -o json | jq -r '[.items[] | select((.metadata.ownerReferences // []) | length == 0) | .metadata.name] | join(" ")')
[ -z "$bare" ] || FAILS+=("$DST has pods nobody owns (restored as bare objects?): $bare")
npods=$(jq length <<<"$pod")
[ "$npods" -eq "$(kc -n $DST get deploy notes -o jsonpath='{.spec.replicas}')" ] \
    || FAILS+=("$DST runs $npods notes pods for a Deployment of $(kc -n $DST get deploy notes -o jsonpath='{.spec.replicas}')")
for kind in deployments services configmaps secrets persistentvolumeclaims; do
    dup=$(kc -n $DST get "$kind" -o json | jq -r '[.items[].metadata.name] | group_by(.) | map(select(length > 1)) | length')
    [ "$dup" -eq 0 ] || FAILS+=("duplicate $kind in $DST")
done
satok=$(kc -n $DST get secrets --field-selector type=kubernetes.io/service-account-token -o name)
[ -z "$satok" ] || FAILS+=("$DST holds ServiceAccount token Secrets copied from the source: $satok (they belong to another namespace's identity)")

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "the restore drill found ${#FAILS[@]} problem(s) (above). $DST is left in place for you to inspect."
fi
kc delete namespace $DST --wait=false >/dev/null 2>&1
pass "backup captured config, credential, identity and data; restore rebuilt a working copy, twice, from the backup alone"
