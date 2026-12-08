#!/usr/bin/env bash
# l03 verify. Runs work/run.sh and checks the result from the outside:
#   - run.sh exits 0; the web front end answers on 127.0.0.1:18431 and reaches the API by
#     name (a note posted through the web reads back through the web);
#   - an export through the web lands as a file in work/exports, which is not world-writable;
#   - both containers: read-only root filesystem, a non-root process, not privileged, not on
#     the host network; the API publishes nothing on the host;
#   - every volume and network the containers use is named course-m04-l03-*;
#   - data survives run.sh replacing the containers, and survives `docker rm -f` of both
#     followed by run.sh.
# It never reads run.sh.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
require_cmd python3

P=course-m04-l03
API=$P-api
WEB=$P-web
URL=http://127.0.0.1:18431
W="$DRILL_DIR/work"
[ -f "$W/run.sh" ] || fail "work/run.sh is missing. Run ./setup.sh first."
for i in api web; do
    docker image inspect "$P-$i:1" >/dev/null 2>&1 || fail "image $P-$i:1 is missing. Run ./setup.sh first."
done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

run_it() {
    if ! ( cd "$W" && timeout 120 bash ./run.sh ) >"$T/run.log" 2>&1; then
        tail -n 10 "$T/run.log" | sed 's/^/    /' >&2
        fail "work/run.sh exited non-zero ($1)."
    fi
}
show_logs() {
    for c in $API $WEB; do
        echo "    --- $c: $(docker inspect -f '{{.State.Status}} (exit {{.State.ExitCode}})' "$c" 2>/dev/null || echo missing)" >&2
        docker logs "$c" 2>&1 | tail -n 4 | sed 's/^/    /' >&2
    done
}
wait_up() {
    if ! wait_for 30 check_http "$URL/healthz" 200; then
        show_logs
        fail "$URL/healthz did not return 200 within 30 s $1. (503 means the web is up but cannot reach the API.)"
    fi
}
notes_have() { curl -s --max-time 5 "$URL/notes" | grep -qF "$1"; }

# -------------------------------------------------------------------- bring up ----
info "running work/run.sh"
run_it "first run"
wait_up "after run.sh"

NOTE="verify-note-$(python3 -c 'import secrets; print(secrets.token_hex(6))')"
code=$(curl -s -o "$T/post" -w '%{http_code}' --max-time 5 -X POST --data "$NOTE" "$URL/notes")
[ "$code" = 201 ] || { show_logs; fail "POST /notes through the web returned $code: $(head -c 200 "$T/post")"; }
notes_have "$NOTE" || fail "the note posted through the web does not come back from GET /notes."
info "the web reaches the API by name; a note round-trips"

# ---------------------------------------------------------------------- export ----
code=$(curl -s -o "$T/exp" -w '%{http_code}' --max-time 5 -X POST "$URL/export")
[ "$code" = 201 ] || { show_logs; fail "POST /export returned $code: $(head -c 200 "$T/exp")"; }
file=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["file"])' "$T/exp" 2>/dev/null)
[ -n "$file" ] && [ -f "$W/exports/$file" ] || fail "the export '$file' is not in work/exports on the host. Is that the directory mounted at /exports?"
grep -qF "$NOTE" "$W/exports/$file" || fail "the export file in work/exports does not contain the note."
perm=$(stat -c '%a' "$W/exports")
[ $(( 0$perm & 02 )) -eq 0 ] || fail "work/exports is world-writable (mode $perm). Fix the ownership mismatch, not the permissions."
info "export written to work/exports/$file (directory mode $perm)"

# ------------------------------------------------------------- runtime settings ----
check_runtime() {
    local c=$1
    [ "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$c")" = true ] || fail "$c does not have a read-only root filesystem."
    [ "$(docker inspect -f '{{.HostConfig.Privileged}}' "$c")" = false ] || fail "$c runs privileged."
    [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$c")" != host ] || fail "$c uses the host network."
    local uid; uid=$(docker exec "$c" cat /proc/1/status 2>/dev/null | awk '/^Uid:/ {print $3}')
    [ -n "$uid" ] || fail "could not read the process UID in $c."
    [ "$uid" != 0 ] || fail "$c's process runs as root (UID 0)."
    docker inspect -f '{{range .Mounts}}{{.Type}} {{.Name}}{{"\n"}}{{end}}' "$c" | while read -r type name; do
        if [ "$type" = volume ]; then
            case $name in $P-*) ;; *) echo "$name" ;; esac
        fi
    done > "$T/badvol"
    [ -s "$T/badvol" ] && fail "$c uses a volume not named $P-* ($(head -n 1 "$T/badvol")): anonymous volumes vanish with the container and nothing can find them."
    docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{"\n"}}{{end}}' "$c" | grep -v "^$P-" | grep -q . \
        && fail "$c is attached to a network not named $P-* ($(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$c"))."
    info "$c: read-only, UID $uid, volumes and networks named $P-*"
}
check_runtime $API
check_runtime $WEB
bound=$(docker inspect -f '{{range $p, $b := .NetworkSettings.Ports}}{{if $b}}{{$p}} {{end}}{{end}}' $API)
[ -z "$bound" ] || fail "the API publishes $bound on the host. Only the web should be reachable from outside."

# ----------------------------------------------------------------- persistence ----
info "running work/run.sh again while everything is up"
run_it "second run, containers already present"
wait_up "after the second run.sh"
notes_have "$NOTE" || fail "the note is gone after run.sh replaced the containers."
info "removing both containers and running work/run.sh from scratch"
docker rm -f $API $WEB >/dev/null 2>&1
run_it "after docker rm -f"
wait_up "after docker rm -f and run.sh"
notes_have "$NOTE" || fail "the note is gone after the containers were removed and recreated."
check_runtime $API >/dev/null
check_runtime $WEB >/dev/null

pass "name resolution, exports, read-only and non-root, and data that survives recreation."
