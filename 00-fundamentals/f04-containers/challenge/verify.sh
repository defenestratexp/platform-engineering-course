#!/usr/bin/env bash
# Grades work/Dockerfile by building it and inspecting the result from the outside:
# image config, image contents, size, and the running container's behaviour, including
# how fast and how cleanly it stops. It never reads the Dockerfile.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
require_cmd tar

IMG=f04-tinyweb:verify
CTR=f04-verify
PORT=18404
MAX_MB=30
STOP_LIMIT=5

[ -f "$DRILL_DIR/work/Dockerfile" ] || fail "work/Dockerfile does not exist yet. See README.md."
T=$(mktemp -d)
cleanup() {
    docker rm -f "$CTR" >/dev/null 2>&1
    docker image rm -f "$IMG" >/dev/null 2>&1
    rm -rf "$T"
}
trap cleanup EXIT
docker rm -f "$CTR" >/dev/null 2>&1

info "building: docker build -f work/Dockerfile ."
if ! docker build -q -f "$DRILL_DIR/work/Dockerfile" -t "$IMG" "$DRILL_DIR" >"$T/build.log" 2>&1; then
    tail -n 15 "$T/build.log" | sed 's/^/    /' >&2
    fail "the image does not build."
fi

info "image config"
user=$(docker image inspect -f '{{.Config.User}}' "$IMG")
case ${user%%:*} in
    ""|root|0) fail "the image runs as root (Config.User is '${user:-unset}'). Set a non-root user." ;;
esac
docker image inspect -f '{{range $p, $_ := .Config.ExposedPorts}}{{$p}} {{end}}' "$IMG" | grep -qw '8080/tcp' \
    || fail "the image does not declare port 8080/tcp (EXPOSE)."

info "image size and contents"
bytes=$(docker image inspect -f '{{.Size}}' "$IMG")
mb=$(( (bytes + 1048575) / 1048576 ))
[ "$mb" -le "$MAX_MB" ] || fail "the image is ${mb} MB; the limit is ${MAX_MB} MB."
docker create --name "$CTR" "$IMG" >/dev/null 2>&1 || fail "docker create failed for the image."
docker export "$CTR" | tar -t > "$T/files" 2>/dev/null
docker rm -f "$CTR" >/dev/null 2>&1
if grep -Eq '(^|/)(usr/local/go/bin/go|go/pkg/mod/)' "$T/files" || grep -Eq '(^|/)bin/go$' "$T/files"; then
    fail "the final image contains the Go toolchain or module cache. Build in one stage, ship from another."
fi

info "running it"
docker run -d --name "$CTR" -p "127.0.0.1:$PORT:8080" "$IMG" >/dev/null 2>"$T/run.err" \
    || fail "docker run failed: $(head -n 3 "$T/run.err")"
if ! wait_for 15 check_http "http://127.0.0.1:$PORT/healthz" 200; then
    state=$(docker inspect -f '{{.State.Status}} (exit {{.State.ExitCode}})' "$CTR" 2>/dev/null)
    docker logs "$CTR" 2>&1 | tail -n 10 | sed 's/^/    log: /' >&2
    fail "GET /healthz on port 8080 did not return 200 within 15s. Container state: $state."
fi
[ "$(curl -s --max-time 3 "http://127.0.0.1:$PORT/healthz" | tr -d '[:space:]')" = ok ] \
    || fail "GET /healthz did not return 'ok'."
id=$(curl -s --max-time 3 "http://127.0.0.1:$PORT/id")
case $id in
    uid=0\ *) fail "the process runs as root inside the container ($id)." ;;
    uid=*) ;;
    *) fail "GET /id returned '$id'; is the right program running?" ;;
esac

info "stopping it: docker stop -t 10"
start=$(date +%s%N)
docker stop -t 10 "$CTR" >/dev/null
ms=$(( ($(date +%s%N) - start) / 1000000 ))
code=$(docker inspect -f '{{.State.ExitCode}}' "$CTR")
if [ "$code" = 137 ]; then
    fail "the container ignored SIGTERM and was killed after the 10s grace period (exit 137, took ${ms} ms). Which process is PID 1, and does it pass the signal on?"
fi
[ "$ms" -lt $((STOP_LIMIT * 1000)) ] || fail "docker stop took ${ms} ms; the limit is ${STOP_LIMIT}s."
[ "$code" = 0 ] || fail "the container exited with status $code after SIGTERM; expected 0 (a clean shutdown)."

pass "multi-stage, non-root, ${mb} MB, serves :8080, stops cleanly in ${ms} ms."
