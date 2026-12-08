#!/usr/bin/env bash
# l01 verify. Two parts:
#   1. work/answers.txt is compared with the live state of the incident containers that
#      setup.sh started (read from docker inspect and the host's /proc), so the answers
#      must come from looking, not from the tutorial.
#   2. work/gateway and work/spooler are built and run with a plain `docker run` (no
#      --init). The gateway must still serve its routing table, and `docker stop` must
#      return in under 2 seconds with exit code 0. The spooler must keep starting jobs,
#      leave no zombie processes behind, and also stop in under 2 seconds.
# Timings are retried once before they count as a failure.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
require_cmd python3

P=course-m04-l01
W="$DRILL_DIR/work"
ANS="$W/answers.txt"
STOP_MS=2000
[ -f "$ANS" ] || fail "work/answers.txt is missing. Run ./setup.sh first."
for c in gateway batch spooler; do
    docker inspect "$P-$c" >/dev/null 2>&1 || fail "container $P-$c is gone. Run ./setup.sh again (your work/ is kept)."
done

T=$(mktemp -d)
cleanup() {
    docker rm -f "$P-gateway-verify" "$P-spooler-verify" >/dev/null 2>&1
    docker image rm -f "$P-gateway:verify" "$P-spooler:verify" >/dev/null 2>&1
    rm -rf "$T"
}
trap cleanup EXIT

# procinfo <host-pid>: prints the process tree under a host PID as
# "pid ppid state comm" lines, read from /proc (so it sees zombies, which docker top doesn't).
procinfo() {
    python3 - "$1" <<'PY'
import os, sys
root = int(sys.argv[1])
procs = {}
for d in os.listdir("/proc"):
    if not d.isdigit():
        continue
    try:
        raw = open(f"/proc/{d}/stat").read()
    except OSError:
        continue
    comm = raw[raw.index("(") + 1: raw.rindex(")")]
    rest = raw[raw.rindex(")") + 2:].split()
    procs[int(d)] = (int(rest[1]), rest[0], comm)
want, frontier = {root}, [root]
while frontier:
    p = frontier.pop()
    for pid, (ppid, _, _) in procs.items():
        if ppid == p and pid not in want:
            want.add(pid)
            frontier.append(pid)
for pid in sorted(want):
    if pid in procs:
        ppid, state, comm = procs[pid]
        print(pid, ppid, state, comm)
PY
}

host_pid() { docker inspect -f '{{.State.Pid}}' "$1" 2>/dev/null; }
need_local_proc() {
    local pid=$1
    [ -n "$pid" ] && [ "$pid" != 0 ] && [ -d "/proc/$pid" ] \
        || unrunnable "cannot see the container's processes in this machine's /proc. Run verify.sh on the Docker host itself (not against a remote DOCKER_HOST or Docker Desktop)."
}

# --------------------------------------------------------------- 1. answers ----
info "checking work/answers.txt against the incident containers"
get() { sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$ANS" | tail -n 1 | sed 's/[[:space:]]*$//'; }
lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
problems=()
oneof() {  # oneof <key> <given> <accepted...>
    local key=$1 given; given=$(lc "$2"); shift 2
    if [ -z "$given" ]; then problems+=("$key has no answer"); return; fi
    local a; for a in "$@"; do [ "$given" = "$(lc "$a")" ] && return; done
    problems+=("$key is wrong")
}

[ "$(docker inspect -f '{{.State.Running}}' "$P-gateway")" = true ] || fail "$P-gateway is not running. Run ./setup.sh again."
[ "$(docker inspect -f '{{.State.Running}}' "$P-spooler")" = true ] || fail "$P-spooler is not running. Run ./setup.sh again."
gpid=$(host_pid "$P-gateway"); need_local_proc "$gpid"
g_comm=$(cat "/proc/$gpid/comm" 2>/dev/null)
g_exe=$(readlink "/proc/$gpid/exe" 2>/dev/null)
g_argv0=$(tr '\0' '\n' < "/proc/$gpid/cmdline" 2>/dev/null | head -n 1)
oneof gateway.pid1 "$(get gateway.pid1)" "$g_comm" "$g_exe" "${g_exe##*/}" "$g_argv0" "${g_argv0##*/}"
app_pid=$(procinfo "$gpid" | awk '$4 ~ /^python/ {print $1; exit}')
[ -n "$app_pid" ] || fail "could not find the gateway's python process; run ./setup.sh again."
oneof gateway.app_host_pid "$(get gateway.app_host_pid)" "$app_pid"
oneof gateway.exit_after_grace "$(get gateway.exit_after_grace)" 137

[ "$(docker inspect -f '{{.State.Status}}' "$P-batch")" = exited ] || fail "$P-batch has not finished yet. Give it a minute, or run ./setup.sh again."
oneof batch.exit_code "$(get batch.exit_code)" "$(docker inspect -f '{{.State.ExitCode}}' "$P-batch")"
oneof batch.oom_killed "$(get batch.oom_killed)" "$(docker inspect -f '{{.State.OOMKilled}}' "$P-batch")"
oneof batch.memory_max "$(get batch.memory_max)" "$(docker inspect -f '{{.HostConfig.Memory}}' "$P-batch")"

spid=$(host_pid "$P-spooler"); need_local_proc "$spid"
znames=$(procinfo "$spid" | awk '$3 == "Z" {print $4}' | sort -u)
[ -n "$znames" ] || fail "$P-spooler has no zombies right now, which should be impossible; run ./setup.sh again."
zaccept=()
for z in $znames; do zaccept+=("$z" "${z%.sh}"); done
oneof spooler.zombie_name "$(get spooler.zombie_name)" "${zaccept[@]}"
oneof spooler.zombie_parent "$(get spooler.zombie_parent)" 1

if [ ${#problems[@]} -gt 0 ]; then
    printf '    %s\n' "${problems[@]}" >&2
    fail "${#problems[@]} answer(s) in work/answers.txt are missing or wrong."
fi
info "all 8 answers match"

# ------------------------------------------------------------------ 2. builds ----
for c in gateway spooler; do
    [ -f "$W/$c/Dockerfile" ] || fail "work/$c/Dockerfile is missing."
    info "building work/$c"
    if ! docker build -q -t "$P-$c:verify" "$W/$c" >"$T/build.log" 2>&1; then
        tail -n 15 "$T/build.log" | sed 's/^/    /' >&2
        fail "work/$c does not build."
    fi
done

ms_now() { date +%s%N | cut -c1-13; }
timed_stop() {  # prints milliseconds taken by docker stop -t 10
    local s; s=$(ms_now); docker stop -t 10 "$1" >/dev/null 2>&1; echo $(( $(ms_now) - s ))
}
logs_tail() { docker logs "$1" 2>&1 | tail -n 8 | sed 's/^/    log: /' >&2; }

# ----------------------------------------------------------------- gateway ----
gateway_round() {
    docker rm -f "$P-gateway-verify" >/dev/null 2>&1
    docker run -d --name "$P-gateway-verify" -p 127.0.0.1:18412:8080 "$P-gateway:verify" >/dev/null 2>"$T/run.err" \
        || fail "docker run of the gateway failed: $(head -n 3 "$T/run.err")"
    if ! wait_for 20 check_http "http://127.0.0.1:18412/healthz" 200; then
        logs_tail "$P-gateway-verify"
        fail "the rebuilt gateway does not answer GET /healthz with 200 (a 503 means its routing table was never prepared)."
    fi
    body=$(curl -s --max-time 3 "http://127.0.0.1:18412/healthz")
    case $body in ok\ [1-9]*) ;; *) fail "GET /healthz returned '$body'; the routing table should have at least one route." ;; esac
    g_ms=$(timed_stop "$P-gateway-verify")
    g_code=$(docker inspect -f '{{.State.ExitCode}}' "$P-gateway-verify")
}
info "gateway: serving and stopping"
gateway_round
if [ "$g_ms" -ge "$STOP_MS" ] || [ "$g_code" != 0 ]; then
    info "gateway stop took ${g_ms} ms with exit $g_code; trying once more"
    gateway_round
fi
if [ "$g_ms" -ge "$STOP_MS" ]; then
    logs_tail "$P-gateway-verify"
    fail "docker stop on the gateway took ${g_ms} ms (limit ${STOP_MS} ms, exit code $g_code). The SIGTERM is not reaching the program that handles it."
fi
[ "$g_code" = 0 ] || { logs_tail "$P-gateway-verify"; fail "the gateway stopped in ${g_ms} ms but exited $g_code, not 0. It has a clean-shutdown path: is it the process getting the signal?"; }
info "gateway stopped in ${g_ms} ms, exit 0"

# ----------------------------------------------------------------- spooler ----
spooler_round() {
    docker rm -f "$P-spooler-verify" >/dev/null 2>&1
    docker run -d --name "$P-spooler-verify" -p 127.0.0.1:18413:8080 "$P-spooler:verify" >/dev/null 2>"$T/run.err" \
        || fail "docker run of the spooler failed: $(head -n 3 "$T/run.err")"
    wait_for 20 check_http "http://127.0.0.1:18413/stats" 200 \
        || { logs_tail "$P-spooler-verify"; fail "the rebuilt spooler does not answer GET /stats."; }
    sleep 6
    local pid; pid=$(host_pid "$P-spooler-verify"); need_local_proc "$pid"
    zmax=0
    for _ in 1 2 3; do
        z=$(procinfo "$pid" | awk '$3 == "Z"' | wc -l)
        [ "$z" -gt "$zmax" ] && zmax=$z
        sleep 1
    done
    jobs=$(curl -s --max-time 3 "http://127.0.0.1:18413/stats" | python3 -c 'import json,sys; print(json.load(sys.stdin)["jobs_started"])' 2>/dev/null)
    s_ms=$(timed_stop "$P-spooler-verify")
}
info "spooler: running it for about 10 seconds"
spooler_round
[ "${jobs:-0}" -ge 10 ] 2>/dev/null || fail "the spooler started only '${jobs:-?}' jobs in ~9 seconds; it should keep starting two a second."
[ "$zmax" = 0 ] || fail "the rebuilt spooler still leaves zombies: up to $zmax <defunct> processes. Something must reap orphans."
if [ "$s_ms" -ge "$STOP_MS" ]; then
    info "spooler stop took ${s_ms} ms; trying once more"
    spooler_round
    [ "$zmax" = 0 ] || fail "the rebuilt spooler leaves zombies: up to $zmax."
    [ "$s_ms" -lt "$STOP_MS" ] || fail "docker stop on the spooler took ${s_ms} ms (limit ${STOP_MS} ms)."
fi
info "spooler: ${jobs} jobs, no zombies, stopped in ${s_ms} ms"

pass "answers correct; gateway stops in ${g_ms} ms with exit 0; spooler reaps its orphans and stops in ${s_ms} ms."
