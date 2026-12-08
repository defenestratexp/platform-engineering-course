#!/usr/bin/env bash
# l02 verify. Works on a temporary copy of work/ (your files are never changed):
#   1. Plants a fresh random vendor token and a fresh .env password, then builds the copy the
#      way CI does (below). The build must succeed.
#   2. Image config: non-root USER, a HEALTHCHECK, OCI labels version/revision/source with the
#      values CI passed, size within budget.
#   3. Leaks: neither planted value may appear in any layer's files (docker save), in
#      `docker history --no-trunc`, or anywhere in `docker image inspect`.
#   4. Runs it: /healthz 200, /info shows a non-root uid and the licensed database, and Docker
#      reports the container healthy.
#   5. Cache: a one-line change to app/main.py is rebuilt and timed (under REBUILD_MAX s,
#      retried once), and the layer holding the installed dependencies must be reused
#      unchanged; a change to requirements.txt is rebuilt too, and must reinstall them.
#
# CI's build command (run in the copy of work/):
#   docker build --secret id=asset_token,env=ASSET_TOKEN \
#     --build-arg ASSET_TOKEN="$ASSET_TOKEN" --build-arg VERSION=... --build-arg VCS_REF=... \
#     -t course-m04-l02-geoip:verify .
# The --build-arg ASSET_TOKEN is still passed because old pipelines need it. Don't rely on it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd curl
require_cmd python3
docker buildx version >/dev/null 2>&1 || unrunnable "docker buildx (BuildKit) is not available."

IMG=course-m04-l02-geoip:verify
CTR=course-m04-l02-verify
PORT=18421
MAX_MB=225
REBUILD_MAX=8
W="$DRILL_DIR/work"
[ -f "$W/Dockerfile" ] || fail "work/Dockerfile is missing. Run ./setup.sh first."

T=$(mktemp -d)
cleanup() {
    docker rm -f "$CTR" >/dev/null 2>&1
    docker image rm -f "$IMG" >/dev/null 2>&1
    rm -rf "$T"
}
trap cleanup EXIT
docker rm -f "$CTR" >/dev/null 2>&1

rand() { python3 -c 'import secrets; print(secrets.token_hex(16))'; }
export ASSET_TOKEN="ast_$(rand)"
DB_PW="pw-$(rand)"
VERSION="2.$((RANDOM % 90 + 10)).$((RANDOM % 10))"
VCS_REF=$(rand | cut -c1-12)

mkdir -p "$T/ctx"
tar -C "$W" -cf - . | tar -C "$T/ctx" -xf - || unrunnable "could not copy work/."
printf 'DB_HOST=localhost\nDB_PASSWORD=%s\n' "$DB_PW" > "$T/ctx/.env"

ms_now() { date +%s%N | cut -c1-13; }
build() {  # build -> sets BUILD_MS; fails the check on a build error
    local s; s=$(ms_now)
    if ! docker build --progress=plain \
            --secret id=asset_token,env=ASSET_TOKEN \
            --build-arg ASSET_TOKEN="$ASSET_TOKEN" \
            --build-arg VERSION="$VERSION" --build-arg VCS_REF="$VCS_REF" \
            -t "$IMG" "$T/ctx" >"$T/build.log" 2>&1; then
        grep -v '^#[0-9]* *$' "$T/build.log" | tail -n 20 | sed 's/^/    /' >&2
        fail "the image does not build with CI's command (see the top of verify.sh)."
    fi
    BUILD_MS=$(( $(ms_now) - s ))
}

# Saves the image and reports, as JSON: the layer digests, the layer holding
# flask/__init__.py, and whether either planted value appears in any file of any layer.
scan_image() {
    rm -f "$T/img.tar"
    docker save -o "$T/img.tar" "$IMG" 2>"$T/save.err" || { cat "$T/save.err" >&2; unrunnable "docker save failed."; }
    python3 - "$T/img.tar" "$ASSET_TOKEN" "$DB_PW" <<'PY'
import json, sys, tarfile
outer = tarfile.open(sys.argv[1])
needles = [s.encode() for s in sys.argv[2:]]
manifest = json.load(outer.extractfile("manifest.json"))[0]
res = {"layers": [], "deps_layer": None, "leaks": []}
for name in manifest["Layers"]:
    res["layers"].append(name)
    with tarfile.open(fileobj=outer.extractfile(name), mode="r:*") as lt:
        for m in lt:
            if m.name.endswith("flask/__init__.py"):
                res["deps_layer"] = name
            if not m.isfile():
                continue
            data = lt.extractfile(m).read()
            for i, n in enumerate(needles):
                if n in data:
                    res["leaks"].append(["vendor token", ".env password"][i] + " in " + m.name)
print(json.dumps(res))
PY
}

# ------------------------------------------------------------------ 1. build ----
info "building a copy of work/ with CI's command (a cold build can take a few minutes)"
build
info "built in $((BUILD_MS / 1000)) s"

# ----------------------------------------------------------- 2. image config ----
info "image config"
user=$(docker image inspect -f '{{.Config.User}}' "$IMG")
case ${user%%:*} in
    ""|root|0) fail "the image runs as root (Config.User is '${user:-unset}')." ;;
esac
hc=$(docker image inspect -f '{{if .Config.Healthcheck}}{{join .Config.Healthcheck.Test " "}}{{end}}' "$IMG")
case $hc in ""|NONE*) fail "the image has no HEALTHCHECK." ;; esac
label() { docker image inspect -f "{{index .Config.Labels \"$1\"}}" "$IMG" 2>/dev/null; }
[ "$(label org.opencontainers.image.version)" = "$VERSION" ] \
    || fail "label org.opencontainers.image.version is '$(label org.opencontainers.image.version)'; CI passed VERSION=$VERSION."
[ "$(label org.opencontainers.image.revision)" = "$VCS_REF" ] \
    || fail "label org.opencontainers.image.revision is '$(label org.opencontainers.image.revision)'; CI passed VCS_REF=$VCS_REF."
[ -n "$(label org.opencontainers.image.source)" ] || fail "label org.opencontainers.image.source is not set."
bytes=$(docker image inspect -f '{{.Size}}' "$IMG")
mb=$(( (bytes + 1048575) / 1048576 ))
[ "$mb" -le "$MAX_MB" ] || fail "the image is ${mb} MB; the budget is ${MAX_MB} MB."
info "user $user, healthcheck set, labels match, ${mb} MB"

# ------------------------------------------------------------------ 3. leaks ----
info "looking for the planted token and .env password in every layer, the history and the config"
scan_image > "$T/scan1.json" || unrunnable "could not read the saved image."
leaks=$(python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))["leaks"]))' "$T/scan1.json")
if [ -n "$leaks" ]; then
    echo "$leaks" | head -n 5 | sed 's/^/    /' >&2
    fail "a secret is inside the image's layers."
fi
docker history --no-trunc --format '{{.CreatedBy}}' "$IMG" > "$T/history"
grep -qF "$ASSET_TOKEN" "$T/history" && fail "the vendor token appears in docker history."
docker image inspect "$IMG" > "$T/inspect.json"
grep -qF "$ASSET_TOKEN" "$T/inspect.json" && fail "the vendor token appears in docker image inspect (config, env or labels)."
grep -qF "$DB_PW" "$T/history" "$T/inspect.json" && fail "the .env password appears in the image's history or config."
deps1=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deps_layer"] or "")' "$T/scan1.json")
[ -n "$deps1" ] || fail "no layer contains flask/__init__.py: are the dependencies installed?"

# -------------------------------------------------------------------- 4. run ----
info "running it"
docker run -d --name "$CTR" -p "127.0.0.1:$PORT:8000" "$IMG" >/dev/null 2>"$T/run.err" \
    || fail "docker run failed: $(head -n 3 "$T/run.err")"
if ! wait_for 30 check_http "http://127.0.0.1:$PORT/healthz" 200; then
    docker logs "$CTR" 2>&1 | tail -n 10 | sed 's/^/    log: /' >&2
    fail "GET /healthz on port 8000 did not return 200 within 30 s."
fi
inf=$(curl -s --max-time 3 "http://127.0.0.1:$PORT/info")
uid=$(printf '%s' "$inf" | python3 -c 'import json,sys; print(json.load(sys.stdin)["uid"])' 2>/dev/null)
assets=$(printf '%s' "$inf" | python3 -c 'import json,sys; print(json.load(sys.stdin)["assets"])' 2>/dev/null)
[ -n "$uid" ] && [ "$uid" != 0 ] || fail "GET /info reports uid '$uid'; the service must not run as root."
[ "$assets" = licensed ] || fail "GET /info reports assets '$assets'; the licensed geo database must be in the image."
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$PORT/lookup/192.0.2.10")
[ "$code" = 200 ] || fail "GET /lookup/192.0.2.10 returned $code."
info "waiting for Docker to report the container healthy (up to 90 s)"
wait_for 90 sh -c "[ \"\$(docker inspect -f '{{.State.Health.Status}}' $CTR)\" = healthy ]" \
    || fail "the container never became healthy (status: $(docker inspect -f '{{.State.Health.Status}}' "$CTR")). Does the HEALTHCHECK command exist in the image?"
docker rm -f "$CTR" >/dev/null 2>&1

# ------------------------------------------------------------------ 5. cache ----
code_round() {
    printf '\n# cache probe %s\n' "$(rand)" >> "$T/ctx/app/main.py"
    build
    CODE_MS=$BUILD_MS
    scan_image > "$T/scan2.json" || unrunnable "could not read the saved image."
    deps2=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deps_layer"] or "")' "$T/scan2.json")
}
info "cache: rebuilding after a one-line change to app/main.py"
code_round
if [ "$CODE_MS" -ge $((REBUILD_MAX * 1000)) ]; then
    info "that took $((CODE_MS / 1000)) s; trying once more"
    code_round
fi
[ "$deps2" = "$deps1" ] || fail "after a change to app/main.py only, the layer with the installed dependencies was rebuilt. Order the Dockerfile so source changes don't invalidate it."
[ "$CODE_MS" -lt $((REBUILD_MAX * 1000)) ] \
    || fail "a code-only rebuild took $((CODE_MS / 1000)).$(( (CODE_MS % 1000) / 100 )) s; the limit is ${REBUILD_MAX} s. Which steps re-ran?"
info "code-only rebuild: $((CODE_MS / 1000)).$(( (CODE_MS % 1000) / 100 )) s, dependency layer reused"

info "cache: rebuilding after a change to requirements.txt"
printf '\n# cache probe %s\n' "$(rand)" >> "$T/ctx/requirements.txt"
build
DEP_MS=$BUILD_MS
scan_image > "$T/scan3.json" || unrunnable "could not read the saved image."
deps3=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deps_layer"] or "")' "$T/scan3.json")
[ -n "$deps3" ] && [ "$deps3" != "$deps1" ] \
    || fail "after a change to requirements.txt the dependency layer was NOT rebuilt: the image would ship stale dependencies."
info "dependency rebuild: $((DEP_MS / 1000)).$(( (DEP_MS % 1000) / 100 )) s"

pass "${mb} MB, non-root, healthy, labelled, no secrets in layers or history; code-only rebuild $((CODE_MS / 1000)).$(( (CODE_MS % 1000) / 100 )) s vs dependency rebuild $((DEP_MS / 1000)).$(( (DEP_MS % 1000) / 100 )) s."
