#!/usr/bin/env bash
# l04 verify.
#   1. work/answers.txt: each answer is normalised, salted and hashed, and compared with the
#      hashes setup.sh stored for this run's incident. Only the number of wrong answers is
#      reported.
#   2. work/run-ledger.sh is run, and the new course-m04-l04-ledger container is checked with
#      docker inspect: the same image; all capabilities dropped and none added;
#      no-new-privileges; a read-only root filesystem; a PID limit (1-200) and a memory limit
#      (at most 256 MiB); not privileged; no host namespaces; seccomp and AppArmor not
#      disabled; no Docker socket mounted. The process's UID (read from /proc/1/status by a
#      helper container sharing its PID namespace) must not be 0.
#   3. It must still work: /healthz and /ready on 127.0.0.1:18441 return 200.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
require_cmd sha256sum

P=course-m04-l04
C=$P-ledger
URL=http://127.0.0.1:18441
HELPER=alpine:3.22
W="$DRILL_DIR/work"
[ -f "$W/.incident" ] || fail "work/.incident is missing. Run ./setup.sh first."
[ -f "$W/answers.txt" ] || fail "work/answers.txt is missing. Run ./setup.sh first."
[ -f "$W/run-ledger.sh" ] || fail "work/run-ledger.sh is missing. Run ./setup.sh first."
docker inspect "$P-cache" >/dev/null 2>&1 || fail "$P-cache is gone. Run ./setup.sh again (a new incident: look again)."
docker image inspect "$P-ledger:1" >/dev/null 2>&1 || fail "image $P-ledger:1 is missing. Run ./setup.sh again."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# ---------------------------------------------------------------- 1. answers ----
info "checking work/answers.txt"
salt=$(sed -n 's/^salt=//p' "$W/.incident")
want() { sed -n "s/^$1=//p" "$W/.incident"; }
get() { sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$W/answers.txt" | tail -n 1 | sed 's/[[:space:]]*$//'; }
norm() {
    local k=$1 v=$2
    v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
    case $k in
        journal_file) v=${v% (deleted)} ;;
        configured_cache) v=$(printf '%s' "${v#tcp://}" | tr '[:upper:]' '[:lower:]') ;;
        cache_listen_port) v=${v%/tcp} ;;
        extra_capability) v=$(printf '%s' "$v" | tr '[:lower:]' '[:upper:]'); v=${v#CAP_} ;;
    esac
    printf '%s' "$v"
}
missing=0; wrong=0
for k in journal_file configured_cache cache_listen_port extra_capability; do
    v=$(get "$k")
    if [ -z "$v" ]; then missing=$((missing + 1)); continue; fi
    got=$(printf '%s' "$salt:$k:$(norm "$k" "$v")" | sha256sum | cut -d' ' -f1)
    [ "$got" = "$(want "$k")" ] || wrong=$((wrong + 1))
done
[ $missing = 0 ] || fail "$missing of 4 answers in work/answers.txt are still empty."
[ $wrong = 0 ] || fail "$wrong of 4 answers in work/answers.txt are wrong."
info "all 4 answers match this incident"

# ---------------------------------------------------------------- 2. relaunch ----
info "running work/run-ledger.sh"
if ! ( cd "$W" && timeout 120 bash ./run-ledger.sh ) >"$T/run.log" 2>&1; then
    tail -n 10 "$T/run.log" | sed 's/^/    /' >&2
    fail "work/run-ledger.sh exited non-zero."
fi
docker inspect "$C" >/dev/null 2>&1 || fail "run-ledger.sh did not leave a container named $C."
q() { docker inspect -f "$1" "$C" 2>/dev/null; }
problems=()

[ "$(q '{{.Config.Image}}')" = "$P-ledger:1" ] || problems+=("it must run the image $P-ledger:1 (it runs $(q '{{.Config.Image}}'))")
q '{{range .HostConfig.CapDrop}}{{.}} {{end}}' | tr '[:lower:]' '[:upper:]' | grep -qwE '(CAP_)?ALL' \
    || problems+=("capabilities: drop ALL")
added=$(q '{{range .HostConfig.CapAdd}}{{.}} {{end}}')
[ -z "${added// /}" ] || problems+=("capabilities: it adds $added; the ledger needs none")
q '{{range .HostConfig.SecurityOpt}}{{.}} {{end}}' | grep -qE '(^| )no-new-privileges(([:=])true)?( |$)' \
    || problems+=("no-new-privileges is not set")
q '{{range .HostConfig.SecurityOpt}}{{.}} {{end}}' | grep -qE '(seccomp|apparmor)[:=]unconfined' \
    && problems+=("seccomp or AppArmor is disabled")
[ "$(q '{{.HostConfig.ReadonlyRootfs}}')" = true ] || problems+=("the root filesystem is writable")
[ "$(q '{{.HostConfig.Privileged}}')" = false ] || problems+=("it runs privileged")
pids=$(q '{{if .HostConfig.PidsLimit}}{{.HostConfig.PidsLimit}}{{else}}0{{end}}')
{ [ "$pids" -ge 1 ] && [ "$pids" -le 200 ]; } 2>/dev/null || problems+=("PID limit is '$pids'; want 1-200")
mem=$(q '{{.HostConfig.Memory}}')
{ [ "$mem" -ge 1 ] && [ "$mem" -le 268435456 ]; } 2>/dev/null || problems+=("memory limit is '$mem' bytes; want one, at most 256 MiB")
for ns in NetworkMode PidMode IpcMode UTSMode UsernsMode; do
    [ "$(q "{{.HostConfig.$ns}}")" = host ] && problems+=("$ns is host")
done
q '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' | grep -q 'docker\.sock$' && problems+=("the Docker socket is mounted")

if [ ${#problems[@]} -gt 0 ]; then
    printf '    %s\n' "${problems[@]}" >&2
    fail "the relaunched ledger isn't hardened yet (${#problems[@]} problem(s))."
fi
info "runtime profile looks right"

# ------------------------------------------------------------------ 3. works ----
if ! wait_for 30 check_http "$URL/healthz" 200; then
    echo "    status: $(q '{{.State.Status}} (exit {{.State.ExitCode}})')" >&2
    docker logs "$C" 2>&1 | tail -n 8 | sed 's/^/    log: /' >&2
    fail "$URL/healthz does not return 200: the hardened ledger doesn't run. Read its logs."
fi
uid=$(docker run --rm --pid "container:$C" "$HELPER" cat /proc/1/status 2>"$T/helper.err" | awk '/^Uid:/ {print $3}')
[ -n "$uid" ] || unrunnable "could not read the ledger's UID with a $HELPER helper: $(head -n 2 "$T/helper.err")"
[ "$uid" != 0 ] || fail "the ledger's process runs as UID 0."
if ! wait_for 20 check_http "$URL/ready" 200; then
    docker logs "$C" 2>&1 | tail -n 5 | sed 's/^/    log: /' >&2
    fail "$URL/ready does not return 200: the ledger still can't reach its cache."
fi

pass "incident diagnosed; the ledger runs as UID $uid with no capabilities, read-only, limited, and ready."
