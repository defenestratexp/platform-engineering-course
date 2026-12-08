#!/usr/bin/env bash
# l16 verify: builds work/Dockerfile as course-m14-notebin:verify-<pid>, inspects its
# size, user and files, then runs it with a temporary copy of your certificate mounted
# at /tls and calls it over HTTPS. Removes the image and container afterwards.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

require_docker
require_db
NB_SCHEME=https
[ -f "$NB_WORK/Dockerfile" ] || fail "there is no work/Dockerfile."
[ -f "$NB_WORK/assets/tls/cert.pem" ] || unrunnable "no work/assets/tls/cert.pem to mount. Run ./setup.sh."
img="course-m14-notebin:verify-$$"; ctr="course-m14-verify-$$"
trap 'docker rm -f "$ctr" >/dev/null 2>&1; docker rmi -f "$img" >/dev/null 2>&1; nb_cleanup' EXIT

info "docker build (the first one pulls the base images)"
docker build -q -t "$img" "$NB_WORK" >"$NB_TMP/build" 2>&1 || { tail -20 "$NB_TMP/build" | sed 's/^/    /' >&2; fail "docker build fails."; }
size=$(docker image inspect -f '{{.Size}}' "$img")
[ "$size" -lt 41943040 ] || fail "the image is $((size/1048576)) MB; keep it under 40 MB."
user=$(docker image inspect -f '{{.Config.User}}' "$img")
case "$user" in
    ""|root|0|0:*|root:*) fail "the image runs as root (User='$user')." ;;
    [0-9]*) ;;
    *) fail "the image's USER is '$user'; use a numeric UID so Kubernetes can verify it isn't root." ;;
esac
ep=$(docker image inspect -f '{{json .Config.Entrypoint}}' "$img")
[ "$ep" != null ] && [ "$ep" != "[]" ] || fail "the image has no ENTRYPOINT: arguments after the image name should be the app's flags."

docker create --name "$ctr" "$img" >/dev/null || fail "docker create fails."
files=$(docker export "$ctr" | tar -t)
docker rm -f "$ctr" >/dev/null
echo "$files" | grep -qE '^(usr/)?bin/(ba|da)?sh$|^(usr/)?bin/busybox$' && fail "the image contains a shell."
echo "$files" | grep -qE '^usr/local/go/|(^|/)bin/go$' && fail "the image contains the Go toolchain."
echo "$files" | grep -qE '(^|/)key\.pem$|\.key$' && fail "the image contains a TLS private key."
echo "$files" | grep -qE '(^|/)\.git/' && fail "the image contains a .git directory."
echo "$files" | grep -qE '(^|/)go\.mod$|\.go$' && fail "the image contains Go source files."

tls="$NB_TMP/tls"; mkdir -p "$tls"
cp "$NB_WORK/assets/tls/cert.pem" "$NB_WORK/assets/tls/key.pem" "$tls/"
chmod 0755 "$tls"; chmod 0644 "$tls"/*.pem
check_port 127.0.0.1 "$NB_PORT" && unrunnable "port $NB_PORT is in use."
docker run -d --name "$ctr" --network host -v "$tls:/tls:ro" "$img" \
    -addr=":$NB_PORT" -dsn="$(nb_dsn)" -tls-cert=/tls/cert.pem -tls-key=/tls/key.pem >/dev/null \
    || fail "docker run fails."
if ! wait_for 20 check_port 127.0.0.1 "$NB_PORT"; then
    docker logs "$ctr" 2>&1 | tail -20 | sed 's/^/    app: /' >&2; fail "the container did not start listening on $NB_PORT."
fi
nb_req GET /; expect_status 200 "GET / from the container"
nb_req GET /static/css/main.css; expect_status 200 "GET /static/css/main.css from the container"
pid=$(docker inspect -f '{{.State.Pid}}' "$ctr")
running_as=$(ps -o uid= -p "$pid" 2>/dev/null | tr -d ' ')
[ -n "$running_as" ] && [ "$running_as" != 0 ] || fail "the app process in the container runs as uid ${running_as:-?}."
pass "image is $((size/1048576)) MB, runs as uid $running_as, has no shell, and serves HTTPS."
