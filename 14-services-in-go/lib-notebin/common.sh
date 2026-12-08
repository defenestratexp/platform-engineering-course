#!/usr/bin/env bash
# Helpers for the module 14 challenges (the notebin build track). Source it
# AFTER lib/drill.sh:
#
#     DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
#     . "$DRILL_DIR/../../../lib/drill.sh"
#     . "$DRILL_DIR/../../lib-notebin/common.sh"
#
# The verifiers build YOUR app from challenge/work/, start it on a spare port and
# talk to it over HTTP(S) and SQL. They check behaviour (status codes, headers,
# rows), never how the code is written.
#
# Environment:
#   NB_PORT       port the verifier runs the app on (default 4471; l01 and l02 use 4000)
#   M14_DB_PORT   host port of the lab database (default 33061; see lib-notebin/db)

NB_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NB_DB="$NB_LIB_DIR/db"
NB_WORK="$DRILL_DIR/work"
NB_PORT=${NB_PORT:-4471}
NB_SCHEME=http          # verifiers from l10 on set NB_SCHEME=https
NB_ADDR_FLAG=1          # l01/l02 set 0: there is no -addr flag yet
NB_DB_CONTAINER=course-m14-mysql
NB_DB_IMAGE=${M14_DB_IMAGE:-mysql:8.4.13}
NB_TMP=$(mktemp -d)
NB_JAR="$NB_TMP/cookies"
NB_PID=""
NB_STATUS=""
NB_BODY="$NB_TMP/body"
NB_HEADERS="$NB_TMP/headers"
NB_CREATED=""           # ids of notes the verifier created
# Notes and users the verifier creates carry this marker so they can be removed.
NB_MARK="verify-$$-$RANDOM"
export GOTOOLCHAIN=local

nb_cleanup() {
    local rc=$?
    set +e
    if [ -n "$NB_PID" ]; then kill "$NB_PID" 2>/dev/null; wait "$NB_PID" 2>/dev/null; fi
    if nb_db_running; then
        nb_sql "DELETE FROM notes WHERE title LIKE '%$NB_MARK%'" >/dev/null 2>&1
        [ -n "$NB_CREATED" ] && nb_sql "DELETE FROM notes WHERE id IN (${NB_CREATED#,})" >/dev/null 2>&1
        nb_sql "DELETE FROM users WHERE email LIKE '$NB_MARK%'" >/dev/null 2>&1
    fi
    rm -rf "$NB_TMP"
    return $rc
}
trap nb_cleanup EXIT

# ----------------------------------------------------------- prerequisites ----

require_go() {
    require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
    local minor; minor=$(go env GOVERSION 2>/dev/null | sed -E 's/^go1\.([0-9]+).*/\1/')
    [ "${minor:-0}" -ge 25 ] 2>/dev/null \
        || unrunnable "Go $(go env GOVERSION) is too old; this module needs Go 1.25 or newer."
}

require_notebin() {
    require_go
    require_cmd curl
    [ -f "$NB_WORK/go.mod" ] || fail "no go.mod in work/. Run ./setup.sh, then build your app in work/."
}

nb_db_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$NB_DB_CONTAINER" 2>/dev/null)" = true ]
}

# require_db: the lab database is up and the app user can log in.
require_db() {
    require_docker
    nb_db_running || unrunnable "the lab database ($NB_DB_CONTAINER) is not running. Run ./setup.sh."
    "$NB_DB" web -N -B -e 'SELECT 1' >/dev/null 2>&1 \
        || unrunnable "the 'web' user can't log in to the lab database. Run ./setup.sh to rebuild it."
}

nb_dsn() { "$NB_DB" dsn; }
nb_test_dsn() { "$NB_DB" test-dsn; }

# nb_sql "<statement>": runs as root on the notebin database, prints rows
# tab-separated without headers. The verifier's own access; the app never
# gets these rights.
nb_sql() { "$NB_DB" root -N -B notebin -e "$1"; }

# ------------------------------------------------------------- run the app ----

nb_goflags() {
    local f="-buildvcs=false"
    [ -d "$NB_WORK/vendor" ] && f="$f -mod=vendor"
    echo "$f"
}

nb_build() {
    info "building work/cmd/web"
    if ! ( cd "$NB_WORK" && GOFLAGS="$(nb_goflags)" go build -o "$NB_TMP/web" ./cmd/web ) >"$NB_TMP/build.log" 2>&1; then
        sed 's/^/    /' "$NB_TMP/build.log" | head -30 >&2
        grep -q 'inconsistent vendoring' "$NB_TMP/build.log" \
            && info "go.mod and vendor/ disagree: run 'go mod vendor' in work/."
        fail "go build ./cmd/web does not compile."
    fi
}

# nb_start [extra flags...]: runs the built binary from work/ (so relative
# paths like ./assets/... resolve the way they do for you). NB_RUN_DIR
# overrides the working directory.
nb_start() {
    local dir=${NB_RUN_DIR:-$NB_WORK} args=()
    check_port 127.0.0.1 "$NB_PORT" && unrunnable "port $NB_PORT is already in use. Stop whatever is on it, or export NB_PORT."
    [ "$NB_ADDR_FLAG" = 1 ] && args+=("-addr=:$NB_PORT")
    ( cd "$dir" && exec "$NB_TMP/web" "${args[@]}" "$@" ) >"$NB_TMP/app.log" 2>&1 &
    NB_PID=$!
    if ! wait_for 20 check_port 127.0.0.1 "$NB_PORT"; then
        sed 's/^/    app: /' "$NB_TMP/app.log" | tail -20 >&2
        fail "the app did not start listening on port $NB_PORT."
    fi
}

nb_stop() {
    [ -n "$NB_PID" ] || return 0
    kill "$NB_PID" 2>/dev/null; wait "$NB_PID" 2>/dev/null; NB_PID=""
}

nb_log() { cat "$NB_TMP/app.log"; }

# ------------------------------------------------------------------- HTTP ----

# nb_req METHOD PATH [curl args...]: sets NB_STATUS, writes NB_BODY and
# NB_HEADERS. Does not follow redirects. One cookie jar per run.
nb_req() {
    local method=$1 path=$2; shift 2
    local m=(-X "$method"); [ "$method" = HEAD ] && m=(--head)
    NB_STATUS=$(curl -sk "${m[@]}" -o "$NB_BODY" -D "$NB_HEADERS" -w '%{http_code}' \
        -b "$NB_JAR" -c "$NB_JAR" --max-time 10 "$@" \
        "$NB_SCHEME://localhost:$NB_PORT$path" 2>/dev/null) || NB_STATUS=000
}

# nb_post PATH field=value ...: a form POST, every field URL-encoded, sent the
# way a browser sends a same-origin form.
nb_post() {
    local path=$1; shift
    local a=() kv base="$NB_SCHEME://localhost:$NB_PORT"
    for kv in "$@"; do a+=(--data-urlencode "$kv"); done
    nb_req POST "$path" -H "Origin: $base" -H "Referer: $base$path" \
        -H "Sec-Fetch-Site: same-origin" "${a[@]}"
}

nb_header() { grep -i "^$1:" "$NB_HEADERS" | tail -1 | cut -d: -f2- | sed 's/^ *//; s/\r$//'; }
nb_body_has() { grep -qE -- "$1" "$NB_BODY"; }

# The CSRF token from the last body's hidden csrf_token field. html/template
# escapes some characters in attribute values, so undo that.
nb_csrf() {
    grep -oE "name=['\"]csrf_token['\"] +value=['\"][^'\"]+" "$NB_BODY" | head -1 \
        | sed -E "s/.*value=['\"]//; s/&#43;/+/g; s/&#61;/=/g; s/&amp;/\&/g"
}

# The note id from a 303 to /note/view/N, remembered for cleanup.
nb_created_id() {
    local id; id=$(nb_header Location | grep -oE '[0-9]+$')
    [ -n "$id" ] && NB_CREATED="$NB_CREATED,$id"
    echo "$id"
}

# Valid create-form fields, titled with the marker so cleanup finds them.
nb_create_note() {
    nb_post /note/create ${1:+"csrf_token=$1"} "title=$NB_MARK title" \
        "body=$NB_MARK body" "expires=7"
}

# nb_signup_login NAME EMAIL PASSWORD: the happy path from l11 on.
nb_signup_login() {
    nb_req GET /user/signup;  expect_status 200 "GET /user/signup"
    nb_post /user/signup "csrf_token=$(nb_csrf)" "name=$1" "email=$2" "password=$3"
    expect_redirect 303 '/user/login' "signup with valid details"
    nb_req GET /user/login;   expect_status 200 "GET /user/login"
    nb_post /user/login "csrf_token=$(nb_csrf)" "email=$2" "password=$3"
    expect_status 303 "login with the right password"
}

# expect_status WANT "what was being checked"
expect_status() {
    [ "$NB_STATUS" = "$1" ] || fail "$2: expected HTTP $1, got $NB_STATUS."
}
# expect_redirect STATUS LOCATION_REGEX "what"
expect_redirect() {
    expect_status "$1" "$3"
    nb_header Location | grep -qE -- "$2" || fail "$3: redirected to '$(nb_header Location)', expected /$2/."
}

# ----------------------------------------------------------- setup helpers ----

# nb_copy_starter: copies starter/ to work/ unless work/ already exists.
nb_copy_starter() {
    if [ -d "$NB_WORK" ]; then
        echo "work/ already exists; leaving your code alone. Delete it to start over." >&2
        return 0
    fi
    cp -R "$DRILL_DIR/starter" "$NB_WORK"
    echo "starter copied to work/."
}

# nb_make_tls DIR: a self-signed certificate for localhost, valid 30 days.
nb_make_tls() {
    local dir=$1
    require_cmd openssl
    if [ -f "$dir/cert.pem" ] && [ -f "$dir/key.pem" ]; then return 0; fi
    mkdir -p "$dir"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
        -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
        -keyout "$dir/key.pem" -out "$dir/cert.pem" >/dev/null 2>&1 \
        || unrunnable "openssl could not create a certificate."
    chmod 600 "$dir/key.pem"
    echo "self-signed TLS certificate written to ${dir#$DRILL_DIR/}/ (git-ignored)."
}

# ------------------------------------------------------- kubernetes helpers ----

# nb_curl_pod NS URL: GETs URL from a short-lived, locked-down curl pod in NS
# and prints the status code (empty if the pod didn't run).
NB_CURL_IMAGE=curlimages/curl:8.11.1
nb_curl_pod() {
    local ns=$1 url=$2 pod="m14-curl-$$-$RANDOM" ovr out
    ovr='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"'$pod'","image":"'$NB_CURL_IMAGE'","command":["curl","-sk","-o","/dev/null","-w","CODE=%{http_code}","--max-time","10","'$url'"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'
    out=$(kc -n "$ns" run "$pod" --rm -i --restart=Never --image="$NB_CURL_IMAGE" \
        --overrides="$ovr" --pod-running-timeout=90s 2>&1)
    kc -n "$ns" delete pod "$pod" --ignore-not-found >/dev/null 2>&1
    echo "$out" | grep -oE 'CODE=[0-9]{3}' | tail -1 | cut -d= -f2
}
