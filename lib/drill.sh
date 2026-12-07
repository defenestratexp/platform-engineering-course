#!/usr/bin/env bash
# Shared helpers for the drill exercises.
#
# Source it from an exercise with:
#     . "$(dirname "$0")/../../../lib/drill.sh"
# Every challenge lives at <repo>/<module>/<lesson>/challenge/ and every drill at
# <repo>/<module>/drills/<slug>/, so ../../../lib is always correct.
#
# EXIT CODE CONTRACT - verify.sh depends on this:
#     0  PASS            the symptom is gone
#     1  FAIL            the symptom is still present
#     2  NOT RUNNABLE    not implemented, or a prerequisite is missing
# 2 is deliberately distinct: "this drill is broken" must never look like
# "you failed this drill".
#
# ASSERTION STYLE. The check_* functions return 0/1 and print nothing, so they
# compose. The assert_* functions wrap them and exit 1 with a message. Use
# assert_* in verify.sh and check_* when you need to branch.
#
# WHAT A verify.sh SHOULD ASSERT: that the SYMPTOM IS GONE. Never that a
# particular file was edited a particular way. There is usually more than one
# correct fix, and a verifier that greps for one of them teaches the learner to
# guess the author instead of to fix the fault.

DRILL_LIB_VERSION=1

# ---------------------------------------------------------------- output ----

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    _C_RED=$'\033[31m'; _C_GRN=$'\033[32m'; _C_YEL=$'\033[33m'; _C_DIM=$'\033[2m'; _C_OFF=$'\033[0m'
else
    _C_RED=''; _C_GRN=''; _C_YEL=''; _C_DIM=''; _C_OFF=''
fi

pass() { printf '%sPASS%s - %s\n' "$_C_GRN" "$_C_OFF" "${1:-symptom is gone}"; exit 0; }
fail() { printf '%sFAIL%s: %s\n' "$_C_RED" "$_C_OFF" "$*" >&2; exit 1; }
unrunnable() { printf '%sNOT RUNNABLE%s: %s\n' "$_C_YEL" "$_C_OFF" "$*" >&2; exit 2; }
info() { printf '  %s%s%s\n' "$_C_DIM" "$*" "$_C_OFF"; }

# ---------------------------------------------------------- prerequisites ----

require_cmd() {
    local c=$1 hint=${2:-}
    command -v "$c" >/dev/null 2>&1 || unrunnable "'$c' is not installed.${hint:+ $hint}"
}
require_docker() {
    require_cmd docker
    docker info >/dev/null 2>&1 || unrunnable "the docker daemon is not reachable."
}
require_compose() {
    require_docker
    docker compose version >/dev/null 2>&1 || unrunnable "'docker compose' (v2) is not available."
}

# ------------------------------------------------------------------ waits ----

# wait_for <timeout_seconds> <command...>
# Polls until the command succeeds. Returns 0 on success, 1 on timeout.
# Exercises are inherently racy - a container takes a moment to listen - and a
# verifier that fails on timing teaches nothing.
wait_for() {
    local timeout=$1; shift
    local deadline=$(( SECONDS + timeout ))
    while [ $SECONDS -lt $deadline ]; do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 1
    done
    return 1
}

# --------------------------------------------------------------- checks -----
# Return 0/1, print nothing.

check_cmd()       { "$@" >/dev/null 2>&1; }
check_resolves()  { getent hosts "$1" >/dev/null 2>&1; }
check_port()      { local h=$1 p=$2 t=${3:-3}; (exec 3<>"/dev/tcp/$h/$p") 2>/dev/null && exec 3>&- 2>/dev/null; }
check_http() {
    local url=$1 want=${2:-200} t=${3:-5}
    require_cmd curl >/dev/null 2>&1 || return 1
    local got; got=$(curl -s -o /dev/null -w '%{http_code}' --max-time "$t" "$url" 2>/dev/null) || return 1
    [ "$got" = "$want" ]
}
check_file_contains() { [ -f "$1" ] && grep -qE -- "$2" "$1"; }

# ------------------------------------------------------------- assertions ----
# Wrap a check and exit 1 with a useful message.

assert_cmd() {
    local desc=$1; shift
    "$@" >/dev/null 2>&1 || fail "$desc"
}
assert_resolves() {
    local host=$1 why=${2:-}
    check_resolves "$host" || fail "the name '$host' does not resolve.${why:+ $why}"
}
assert_port() {
    local h=$1 p=$2 why=${3:-}
    wait_for 10 check_port "$h" "$p" || fail "nothing is accepting connections on $h:$p.${why:+ $why}"
}
assert_http() {
    local url=$1 want=${2:-200} why=${3:-}
    wait_for 15 check_http "$url" "$want" || fail "$url did not return $want.${why:+ $why}"
}
assert_file_contains() {
    local f=$1 pat=$2 why=${3:-}
    check_file_contains "$f" "$pat" || fail "$f does not match /$pat/.${why:+ $why}"
}

# ------------------------------------------------------ kubernetes helpers ----
# The Kubernetes drills run on a local k3d cluster named `practice`, each in its own
# namespace. Override the context with DRILL_KUBE_CONTEXT.

DRILL_KUBE_CONTEXT=${DRILL_KUBE_CONTEXT:-k3d-practice}
kc() { kubectl --context "$DRILL_KUBE_CONTEXT" "$@"; }

require_kube() {
    require_cmd kubectl
    kc get --raw /readyz >/dev/null 2>&1 \
        || unrunnable "cluster context '$DRILL_KUBE_CONTEXT' is not reachable. Start it with: k3d cluster start practice"
}

# Ready replicas of a Deployment, 0 if it does not exist.
k8s_ready_replicas() {
    local ns=$1 deploy=$2 n
    n=$(kc -n "$ns" get deploy "$deploy" -o jsonpath='{.status.readyReplicas}' 2>/dev/null) || n=0
    echo "${n:-0}"
}
check_k8s_ready() {
    local ns=$1 deploy=$2 want=${3:-1}
    [ "$(k8s_ready_replicas "$ns" "$deploy")" -ge "$want" ]
}
assert_k8s_ready() {
    local ns=$1 deploy=$2 want=${3:-1} why=${4:-}
    wait_for 60 check_k8s_ready "$ns" "$deploy" "$want" \
        || fail "deployment $ns/$deploy does not have $want ready replica(s).${why:+ $why}"
}

# ------------------------------------------------- docker compose helpers ----
# All rooted at the exercise directory, so they work regardless of cwd.

dc() { ( cd "${DRILL_DIR:-$(dirname "${BASH_SOURCE[1]}")}" && docker compose "$@" ); }
dc_running() { dc ps --status running --services 2>/dev/null | grep -qx "$1"; }
dc_exec() { local svc=$1; shift; dc exec -T "$svc" "$@"; }

assert_dc_running() {
    local svc=$1
    dc_running "$svc" || fail "the '$svc' service is not running - run ./setup.sh first."
}
# Resolve a name from INSIDE a service container. This is the compose-network
# question, which is not the same as whether the drill host can resolve it.
assert_dc_resolves() {
    local svc=$1 host=$2 why=${3:-}
    dc_exec "$svc" getent hosts "$host" >/dev/null 2>&1 \
        || fail "'$svc' cannot resolve the name '$host'.${why:+ $why}"
}
