#!/usr/bin/env bash
# l01 verify: builds work/ offline (-mod=vendor) on a temporary copy and runs the binary
# against the cluster in namespace m13-l01:
#   1. bump: 8 copies x 5 calls at once must add exactly 40; a missing ConfigMap is an error
#   2. apply: server-side apply next to another field manager (kubectl as
#      "team-dashboard"): other fields survive, dropped fields go, a conflict exits 3 and
#      names the other manager, --force takes ownership, a built-in kind from a named API
#      group is mapped correctly, and a cluster-scoped object is refused
#   3. watch: through a `kubectl proxy` that verify kills and restarts mid-stream, with
#      changes made while it is down; the output must be exactly the change history after
#      --since, no gaps, no repeats. Then a resume from the middle, then a too-old version.
# It reads nothing in your source; any program that behaves this way passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd jq
require_kube

NS=m13-l01
kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade builds offline)."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=vendor

T=$(mktemp -d)
PROXY_PID=""
WATCH_PID=""
BUMP_PIDS=()
cleanup() {
    for p in $PROXY_PID $WATCH_PID "${BUMP_PIDS[@]}"; do kill "$p" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
show() { sed 's/^/    /' "$1" | head -n "${2:-20}" >&2; }

mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src" || unrunnable "cannot enter the temporary copy"
info "go build, gofmt, go vet"
go build -o "$T/apitool" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(find . -name '*.go' -not -path './vendor/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
cd "$T" || exit 2

AT="$T/apitool"
CTX=(--context "$DRILL_KUBE_CONTEXT" --namespace "$NS")
# A clean slate for this run.
kc -n "$NS" delete configmaps counter settings w-a w-b w-c w-noise --ignore-not-found >/dev/null 2>&1
kc -n "$NS" delete role reader --ignore-not-found >/dev/null 2>&1

# ---------------------------------------------------------------- part 1: bump -------
info "part 1: 8 concurrent writers x 5 bumps"
kc -n "$NS" create configmap counter --from-literal=count=0 >/dev/null || unrunnable "could not create the counter ConfigMap"
: >"$T/bumpfail"
for i in $(seq 1 8); do
    (
        for j in $(seq 1 5); do
            timeout 60 "$AT" bump "${CTX[@]}" --name counter >>"$T/bump.log" 2>&1 || echo "writer $i call $j" >>"$T/bumpfail"
        done
    ) &
    BUMP_PIDS+=($!)
done
for p in "${BUMP_PIDS[@]}"; do wait "$p"; done
BUMP_PIDS=()
if [ -s "$T/bumpfail" ]; then
    grep -m3 -v '^$' "$T/bump.log" | sed 's/^/    /' >&2
    fail "$(wc -l <"$T/bumpfail") of 40 bump calls exited non-zero (first errors above). If they were conflicts: a conflict is not a failure, retry it."
fi
got=$(kc -n "$NS" get configmap counter -o jsonpath='{.data.count}')
[ "$got" = 40 ] || fail "after 40 successful bumps the count is '$got', not 40: increments were lost."
timeout 30 "$AT" bump "${CTX[@]}" --name m13-l01-missing >/dev/null 2>&1
rc=$?
[ $rc -ne 124 ] || fail "bump on a ConfigMap that does not exist hung; it should fail at once."
[ $rc -ne 0 ] || fail "bump on a ConfigMap that does not exist exited 0."

# --------------------------------------------------------------- part 2: apply -------
info "part 2: server-side apply next to another field manager"
cat >"$T/dash.yaml" <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: settings
  labels:
    app: dashboard
data:
  theme: dark
  shared: "1"
YAML
kc -n "$NS" apply --server-side --field-manager=team-dashboard -f "$T/dash.yaml" >/dev/null \
    || unrunnable "kubectl could not apply the team-dashboard fixture"

cat >"$T/p1.yaml" <<'YAML'
# platform defaults, first version
apiVersion: v1
kind: ConfigMap
metadata:
  name: settings
data:
  region: eu-west
  tier: gold
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: reader
rules:
- apiGroups: [""]
  resources: ["configmaps"]
  verbs: ["get", "list", "watch"]
YAML
timeout 60 "$AT" apply "${CTX[@]}" --manager platform-tool "$T/p1.yaml" >"$T/a1.out" 2>"$T/a1.err"
rc=$?
[ $rc -eq 0 ] || { show "$T/a1.err"; fail "apply of a ConfigMap and a Role exited $rc."; }
cm() { kc -n "$NS" get configmap settings -o json --show-managed-fields; }
data=$(cm | jq -cS '.data')
[ "$data" = '{"region":"eu-west","shared":"1","theme":"dark","tier":"gold"}' ] \
    || fail "after the first apply, settings.data is $data; want the two team-dashboard keys kept and region/tier added."
[ "$(cm | jq -r '.metadata.labels.app')" = dashboard ] || fail "the first apply removed team-dashboard's label."
owned=$(cm | jq -c '[.metadata.managedFields[] | select(.manager=="platform-tool" and .operation=="Apply") | .fieldsV1["f:data"] // {} | keys[]] | sort')
[ "$owned" = '["f:region","f:tier"]' ] \
    || fail "managedFields should show manager platform-tool (operation Apply) owning exactly data.region and data.tier; it shows $owned. Is it a real server-side apply with that field manager?"
kc -n "$NS" get role reader -o json --show-managed-fields 2>/dev/null \
    | jq -e '[.metadata.managedFields[] | select(.manager=="platform-tool" and .operation=="Apply")] | length == 1' >/dev/null \
    || fail "Role reader was not server-side applied by platform-tool (an object from the rbac.authorization.k8s.io group: check how you map kind to resource)."

cat >"$T/p2.yaml" <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: settings
data:
  region: eu-west
YAML
timeout 60 "$AT" apply "${CTX[@]}" --manager platform-tool "$T/p2.yaml" >/dev/null 2>"$T/a2.err" \
    || { show "$T/a2.err"; fail "the second apply (tier dropped from the file) failed."; }
data=$(cm | jq -cS '.data')
[ "$data" = '{"region":"eu-west","shared":"1","theme":"dark"}' ] \
    || fail "after applying a file without data.tier, settings.data is $data; want tier gone and team-dashboard's keys untouched."

cat >"$T/p3.yaml" <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: settings
data:
  region: eu-west
  shared: "2"
YAML
timeout 60 "$AT" apply "${CTX[@]}" --manager platform-tool "$T/p3.yaml" >/dev/null 2>"$T/a3.err"
rc=$?
[ $rc -eq 3 ] || { show "$T/a3.err"; fail "applying data.shared=2 (owned by team-dashboard with value 1) without --force exited $rc; the contract says 3."; }
grep -q team-dashboard "$T/a3.err" || { show "$T/a3.err"; fail "the conflict message on stderr does not name the other manager (team-dashboard)."; }
[ "$(cm | jq -r '.data.shared')" = 1 ] || fail "a refused apply still changed data.shared."
timeout 60 "$AT" apply "${CTX[@]}" --manager platform-tool --force "$T/p3.yaml" >/dev/null 2>"$T/a4.err" \
    || { show "$T/a4.err"; fail "apply --force exited non-zero."; }
[ "$(cm | jq -r '.data.shared')" = 2 ] || fail "apply --force did not set data.shared to 2."
[ "$(cm | jq -r '.data.theme')" = dark ] || fail "apply --force removed team-dashboard's data.theme."
cm | jq -e '[.metadata.managedFields[] | select(.manager=="team-dashboard") | .fieldsV1["f:data"] // {} | has("f:shared")] | any | not' >/dev/null \
    || fail "after --force, team-dashboard still owns data.shared; force should move ownership to platform-tool."

cat >"$T/ns.yaml" <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: m13-l01-must-not-exist
YAML
timeout 60 "$AT" apply "${CTX[@]}" --manager platform-tool "$T/ns.yaml" >/dev/null 2>&1
rc=$?
if kc get namespace m13-l01-must-not-exist >/dev/null 2>&1; then
    kc delete namespace m13-l01-must-not-exist --wait=false >/dev/null 2>&1
    fail "apply created a cluster-scoped Namespace; the contract says refuse cluster-scoped objects."
fi
[ $rc -ne 0 ] && [ $rc -ne 3 ] || fail "apply of a cluster-scoped object exited $rc; want a failure (1), not success or a conflict."

# --------------------------------------------------------------- part 3: watch -------
info "part 3: a watch that survives its connection being cut"
PORT=""
for _ in $(seq 1 30); do
    p=$(( 20000 + RANDOM % 20000 ))
    check_port 127.0.0.1 "$p" || { PORT=$p; break; }
done
[ -n "$PORT" ] || unrunnable "could not find a free local port for kubectl proxy"
start_proxy() {
    # kubectl itself, not the kc function: $! must be the proxy process, so killing it
    # really cuts the connection.
    kubectl --context "$DRILL_KUBE_CONTEXT" proxy --address=127.0.0.1 --port="$PORT" >>"$T/proxy.log" 2>&1 &
    PROXY_PID=$!
    wait_for 15 check_port 127.0.0.1 "$PORT" || unrunnable "kubectl proxy did not start on port $PORT: $(tail -1 "$T/proxy.log")"
}
stop_proxy() {
    kill "$PROXY_PID" 2>/dev/null; wait "$PROXY_PID" 2>/dev/null; PROXY_PID=""
    for _ in $(seq 1 20); do check_port 127.0.0.1 "$PORT" || return 0; sleep 0.5; done
    unrunnable "kubectl proxy on port $PORT did not stop"
}
cat >"$T/proxy.kubeconfig" <<YAML
apiVersion: v1
kind: Config
clusters:
- name: proxy
  cluster:
    server: http://127.0.0.1:$PORT
users:
- name: proxy
  user: {}
contexts:
- name: proxy
  context:
    cluster: proxy
    user: proxy
current-context: proxy
YAML
mk() { # mk NAME V LABEL -> prints the new resourceVersion
    printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"%s","labels":{"watch":"%s"}},"data":{"v":"%s"}}' "$1" "$3" "$2" \
        | kc -n "$NS" create -f - -o jsonpath='{.metadata.resourceVersion}'
}
setv() { kc -n "$NS" patch configmap "$1" --type merge -p "{\"data\":{\"v\":\"$2\"}}" -o jsonpath='{.metadata.resourceVersion}'; }

start_proxy
rv0=$(kc get --raw "/api/v1/namespaces/$NS/configmaps?labelSelector=watch%3Dyes" | jq -r '.metadata.resourceVersion')
[ -n "$rv0" ] && [ "$rv0" != null ] || unrunnable "could not read the list resourceVersion for the watch test"

timeout 90 "$AT" watch --kubeconfig "$T/proxy.kubeconfig" --context proxy --namespace "$NS" \
    --selector watch=yes --since "$rv0" --count 7 >"$T/w.out" 2>"$T/w.err" &
WATCH_PID=$!
sleep 2
mk w-a 1 yes >/dev/null
mk w-noise 1 no >/dev/null
rv2=$(setv w-a 2)
mk w-b 1 yes >/dev/null
lines() { [ "$(wc -l <"$T/w.out")" -ge "$1" ]; }
wait_for 20 lines 3 || { show "$T/w.err"; fail "watch printed $(wc -l <"$T/w.out") line(s) in 20s; after 3 changes it should have printed 3: $(tr '\n' '|' <"$T/w.out")"; }
info "cutting the connection: the proxy goes away for a few seconds"
stop_proxy
setv w-a 3 >/dev/null
kc -n "$NS" delete configmap w-b >/dev/null
mk w-c 1 yes >/dev/null
setv w-noise 2 >/dev/null
sleep 4
start_proxy
sleep 2
setv w-a 4 >/dev/null
for _ in $(seq 1 40); do kill -0 "$WATCH_PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$WATCH_PID" 2>/dev/null; then
    show "$T/w.err" 6
    echo "    want: ADDED w-a 1|MODIFIED w-a 2|ADDED w-b 1|MODIFIED w-a 3|DELETED w-b 1|ADDED w-c 1|MODIFIED w-a 4|" >&2
    echo "    got:  $(tr '\n' '|' <"$T/w.out")" >&2
    fail "watch did not finish after the 7 changes. Does it reconnect after the connection drops, from where it left off, without relisting?"
fi
wait "$WATCH_PID"; rc=$?; WATCH_PID=""
printf '%s\n' "ADDED w-a 1" "MODIFIED w-a 2" "ADDED w-b 1" "MODIFIED w-a 3" "DELETED w-b 1" "ADDED w-c 1" "MODIFIED w-a 4" >"$T/w.want"
sed -e 's/[[:space:]]*$//' -e '/^$/d' "$T/w.out" >"$T/w.got"
diff -q "$T/w.want" "$T/w.got" >/dev/null || {
    echo "    want: $(tr '\n' '|' <"$T/w.want")" >&2
    echo "    got:  $(tr '\n' '|' <"$T/w.got")" >&2
    fail "the watch output is not exactly the 7 changes after --since (missed, repeated, relisted, or unlabelled objects included)."
}
[ $rc -eq 0 ] || fail "watch printed the right 7 lines but exited $rc."
stop_proxy

timeout 30 "$AT" watch "${CTX[@]}" --selector watch=yes --since "$rv2" --count 2 >"$T/w2.out" 2>"$T/w2.err" \
    || { show "$T/w2.err"; fail "watch from the middle of the history (--since $rv2) failed."; }
printf '%s\n' "ADDED w-b 1" "MODIFIED w-a 3" | diff -q - <(sed -e 's/[[:space:]]*$//' -e '/^$/d' "$T/w2.out") >/dev/null \
    || fail "watch --since $rv2 --count 2 should print 'ADDED w-b 1|MODIFIED w-a 3'; it printed: $(tr '\n' '|' <"$T/w2.out")"

timeout 30 "$AT" watch "${CTX[@]}" --selector watch=yes --since 1 --count 1 >"$T/w3.out" 2>"$T/w3.err"
rc=$?
[ $rc -ne 124 ] || fail "watch --since 1 hung; the server answers that with 410 Gone at once, which is final."
[ $rc -eq 3 ] || { show "$T/w3.err" 5; fail "watch --since 1 (long compacted) exited $rc; the contract says 3."; }
[ ! -s "$T/w3.out" ] || fail "watch --since 1 printed event lines although it could not watch from there."

pass "bump never loses a write, apply shares objects with other field managers, and watch resumes exactly where it was cut off."
