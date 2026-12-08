#!/usr/bin/env bash
# l02 verify: builds work/ offline (-mod=vendor) on a temporary copy, resets the fixtures
# in m13-l02 (manifests/fixtures.yaml), and runs your controller against the cluster
# through two proxies:
#     controller -> counting proxy (a few lines of Go, below) -> kubectl proxy -> API server
# The counting proxy records the method and URL of every request, which is how verify
# knows whether the controller writes or lists when nothing has changed.
#   1. it takes over the stale inventory and converges on the starting state
#   2. Deployments are scaled, re-imaged, labelled, deleted and created: it follows
#   3. someone edits the inventory, then deletes it: it repairs both
#   4. 12 quiet seconds: no writes, and no list calls beyond a stray informer relist
#   5. it is stopped (SIGTERM, must exit), the world changes, including deletes it never
#      sees an event for, and it is started again: it converges
#   6. another quiet window
# It reads nothing in your source; any controller that behaves this way passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd jq
require_kube

NS=m13-l02
kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade builds offline)."
export GOTOOLCHAIN=local GOPROXY=off

T=$(mktemp -d)
KPROXY_PID=""
CPROXY_PID=""
CTL_PID=""
cleanup() {
    for p in $CTL_PID $CPROXY_PID $KPROXY_PID; do kill "$p" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
show() { sed 's/^/    /' "$1" | tail -n "${2:-15}" >&2; }

# ---------------------------------------------------------------- build ------------
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src" || unrunnable "cannot enter the temporary copy"
info "go build, gofmt, go vet"
GOFLAGS=-mod=vendor go build -o "$T/inventory" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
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

start_ctl() {
    "$T/inventory" --kubeconfig "$T/kubeconfig" --context counted --namespace "$NS" >>"$T/ctl.log" 2>&1 &
    CTL_PID=$!
}
stop_ctl() {
    kill -TERM "$CTL_PID" 2>/dev/null
    for _ in $(seq 1 20); do kill -0 "$CTL_PID" 2>/dev/null || break; sleep 0.5; done
    if kill -0 "$CTL_PID" 2>/dev/null; then
        kill -KILL "$CTL_PID" 2>/dev/null; CTL_PID=""
        fail "the controller did not exit within 10s of SIGTERM. run must return when its context is cancelled."
    fi
    wait "$CTL_PID" 2>/dev/null; CTL_PID=""
}
alive() { kill -0 "$CTL_PID" 2>/dev/null || { show "$T/ctl.log"; fail "the controller exited on its own."; }; }

# ---------------------------------------------------------------- helpers ----------
inv() { kc -n "$NS" get configmap inventory -o json 2>/dev/null; }
inv_is() { # inv_is '<compact sorted json of data>'
    local d
    d=$(inv) || return 1
    [ "$(jq -cS '.data // {}' <<<"$d")" = "$1" ] \
        && [ "$(jq -r '.metadata.labels["app.kubernetes.io/managed-by"] // ""' <<<"$d")" = inventory-controller ]
}
expect() { # expect SECONDS '<json>' WHAT
    alive
    wait_for "$1" inv_is "$2" && return 0
    echo "    want: $2" >&2
    echo "    got:  $(inv | jq -cS '{labels: .metadata.labels, data: (.data // {})}' 2>/dev/null || echo 'no ConfigMap')" >&2
    show "$T/ctl.log" 8
    fail "$3"
}
deploy() { # deploy NAME REPLICAS|- TRACKED(yes/no) IMAGE...
    local name=$1 replicas=$2 tracked=$3; shift 3
    local ctrs="" i=0 img
    for img in "$@"; do
        ctrs+="${ctrs:+,}{\"name\":\"c$i\",\"image\":\"$img\"}"; i=$((i+1))
    done
    local labels='{}' rep=""
    [ "$tracked" = yes ] && labels='{"inventory.course.example.dev/track":"true"}'
    [ "$replicas" != - ] && rep="\"replicas\":$replicas,"
    printf '{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"%s","labels":%s},"spec":{%s"selector":{"matchLabels":{"app":"%s"}},"template":{"metadata":{"labels":{"app":"%s"}},"spec":{"nodeSelector":{"course.example.dev/never":"true"},"containers":[%s]}}}}' \
        "$name" "$labels" "$rep" "$name" "$name" "$ctrs" | kc -n "$NS" apply -f - >/dev/null
}
mark() { wc -l <"$T/requests.log" 2>/dev/null || echo 0; }
quiet_window() { # quiet_window SECONDS WHAT
    sleep 3
    local from; from=$(mark)
    sleep "$1"
    alive
    tail -n +"$((from + 1))" "$T/requests.log" >"$T/window.log"
    local writes lists
    writes=$(grep -cE '^(POST|PUT|PATCH|DELETE) .*/configmaps' "$T/window.log" || true)
    lists=$(grep -E '^GET ' "$T/window.log" | grep -vc 'watch=true' || true)
    if [ "$writes" -gt 0 ]; then
        grep -E '^(POST|PUT|PATCH|DELETE) ' "$T/window.log" | head -5 | sed 's/^/    /' >&2
        fail "$2: nothing changed for $1s, but the controller sent $writes write(s) to ConfigMaps. Compare before you write."
    fi
    if [ "$lists" -gt 2 ]; then
        grep -E '^GET ' "$T/window.log" | grep -v 'watch=true' | head -5 | sed 's/^/    /' >&2
        fail "$2: nothing changed for $1s, but the controller made $lists GET/list requests. Read from listers (the informer cache), not the API."
    fi
}

# ---------------------------------------------------------------- run --------------
info "resetting the fixtures in $NS"
kc -n "$NS" delete deployments --all --wait=true >/dev/null 2>&1
kc -n "$NS" delete configmap inventory --ignore-not-found --wait=true >/dev/null 2>&1
kc -n "$NS" apply -f "$DRILL_DIR/manifests/fixtures.yaml" >/dev/null || unrunnable "could not apply the fixtures"

info "step 1: start, take over the stale inventory"
start_ctl
expect 30 '{"api":"1 registry.example.com/api:2.0,registry.example.com/log-agent:0.9","web":"2 registry.example.com/web:1.4"}' \
    "within 30s of starting, the inventory should list exactly the two tracked Deployments (and carry the managed-by label)."

info "step 2: the Deployments change"
kc -n "$NS" scale deployment web --replicas=3 >/dev/null
kc -n "$NS" set image deployment/web web=registry.example.com/web:1.5 >/dev/null
kc -n "$NS" label deployment batch inventory.course.example.dev/track=true >/dev/null
kc -n "$NS" delete deployment api --wait=false >/dev/null
deploy cache - yes registry.example.com/cache:7
expect 20 '{"batch":"1 registry.example.com/batch:5","cache":"1 registry.example.com/cache:7","web":"3 registry.example.com/web:1.5"}' \
    "the inventory did not follow: web scaled to 3 and re-imaged, batch labelled, api deleted, cache created."
kc -n "$NS" label deployment batch inventory.course.example.dev/track=false --overwrite >/dev/null
expect 20 '{"cache":"1 registry.example.com/cache:7","web":"3 registry.example.com/web:1.5"}' \
    "batch's label changed to track=false; only track=true counts."

info "step 3: someone edits the inventory, then deletes it"
kc -n "$NS" patch configmap inventory --type merge -p '{"data":{"rogue":"9 x","web":"0 wrong"}}' >/dev/null
expect 15 '{"cache":"1 registry.example.com/cache:7","web":"3 registry.example.com/web:1.5"}' \
    "a hand edit to the inventory (a rogue key, a wrong value) was not repaired within 15s. Do you watch the ConfigMap too?"
kc -n "$NS" delete configmap inventory >/dev/null
expect 15 '{"cache":"1 registry.example.com/cache:7","web":"3 registry.example.com/web:1.5"}' \
    "the inventory was deleted and not recreated within 15s."

info "step 4: a quiet window (12s)"
quiet_window 12 "steady state"

info "step 5: stop, change the world, start again"
stop_ctl
kc -n "$NS" delete deployment web --wait=false >/dev/null
deploy queue 0 yes registry.example.com/queue:3 registry.example.com/metrics:1
kc -n "$NS" scale deployment cache --replicas=4 >/dev/null
kc -n "$NS" patch configmap inventory --type merge -p '{"data":{"junk":"1 x"}}' >/dev/null
sleep 2
start_ctl
expect 30 '{"cache":"4 registry.example.com/cache:7","queue":"0 registry.example.com/queue:3,registry.example.com/metrics:1"}' \
    "after a restart, the inventory should converge on the current world, including web, deleted while the controller was down."

info "step 6: another quiet window (10s)"
quiet_window 10 "after the restart"
stop_ctl

pass "the inventory follows the world, repairs itself, survives a restart, and stays quiet when nothing changes."
