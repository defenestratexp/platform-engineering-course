#!/usr/bin/env bash
# Grades the multi-module repo in work/. Everything runs on a temporary copy. CI conditions:
# no network (GOPROXY=off), go.mod files are not rewritten (-mod=readonly), and each module
# is built on its own, without the workspace (GOWORK=off). Then:
#   1. gofmt, build, vet and test every module; go.mod files must be tidy
#   2. a test of its own is added to libs/retry, importing it by its v2 path
#   3. the deployer must also build inside the workspace (go.work)
#   4. the deployer's dependency graph must use retry v2 and the health package's public API
#   5. the deployer binary is run with an empty environment and must print the plan
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -d "$W/services/deployer" ] || fail "work/ is missing. Run ./setup.sh first."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=readonly

T=$(mktemp -d); trap 'kill $PYPID 2>/dev/null; rm -rf "$T"' EXIT
PYPID=
R="$T/repo"
mkdir -p "$R" && cp -R "$W/." "$R/"
cp "$DRILL_DIR/starter/libs/retry/retry_test.go" "$R/libs/retry/retry_test.go"

show() { sed 's/^/    /' "$T/.out" | head -n 25 >&2; }

info "gofmt"
unformatted=$(cd "$R" && gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"

cat > "$R/libs/retry/zz_verify_test.go" <<'GO'
package retry_test

import (
	"testing"
	"time"

	"example.com/platform/libs/retry/v2"
)

func TestVerifyImportedAsV2(t *testing.T) {
	got := retry.Policy{Attempts: 3, Base: time.Second, Max: 90 * time.Second}.Delays()
	if len(got) != 2 || got[0] != time.Second || got[1] != 2*time.Second {
		t.Fatalf("Delays() = %v", got)
	}
}
GO

for m in libs/retry libs/health services/deployer; do
    info "GOWORK=off: build, vet, test, tidy check in $m"
    ( cd "$R/$m" && GOWORK=off go build ./... ) >"$T/.out" 2>&1 || { show; fail "$m does not build on its own (GOWORK=off), as CI builds it."; }
    ( cd "$R/$m" && GOWORK=off go vet ./... ) >"$T/.out" 2>&1 || { show; fail "go vet (which also compiles the tests, including the one verify.sh added) fails in $m."; }
    ( cd "$R/$m" && GOWORK=off go test -race -count=1 ./... ) >"$T/.out" 2>&1 || { show; fail "go test fails in $m."; }
    ( cd "$R/$m" && GOWORK=off go mod tidy -diff ) >"$T/.out" 2>&1 || { show; fail "$m/go.mod is not tidy (go mod tidy would change it)."; }
done

info "workspace mode"
[ -f "$R/go.work" ] || fail "work/go.work is gone. Keep the workspace: developers use it."
( cd "$R/services/deployer" && GOWORK="$R/go.work" go build ./... ) >"$T/.out" 2>&1 || { show; fail "the deployer does not build inside the workspace (go.work)."; }

info "dependency graph"
deps=$(cd "$R/services/deployer" && GOWORK=off go list -deps ./... 2>&1) || fail "go list -deps failed in services/deployer."
echo "$deps" | grep -qx 'example.com/platform/libs/retry/v2' \
    || fail "the deployer does not import example.com/platform/libs/retry/v2."
if echo "$deps" | grep -E '^example\.com/platform/libs/retry(/|$)' | grep -vqE '^example\.com/platform/libs/retry/v2(/|$)'; then
    fail "the deployer's dependencies still include a non-v2 retry package path: $(echo "$deps" | grep -E '^example\.com/platform/libs/retry' | tr '\n' ' ')"
fi
echo "$deps" | grep -qx 'example.com/platform/libs/health' \
    || fail "the deployer does not use the health package (example.com/platform/libs/health) for -check."

info "build and run the deployer with an empty environment"
( cd "$R/services/deployer" && GOWORK=off go build -o "$T/deployer" . ) >"$T/.out" 2>&1 || { show; fail "go build of the deployer command failed."; }
run() { env -i PATH="/usr/bin:/bin" "$@" "$T/deployer" "${ARGS[@]}" >"$T/stdout" 2>"$T/stderr"; echo $? >"$T/rc"; }

ARGS=(-targets web,api,worker); run
[ "$(cat "$T/rc")" = 0 ] || { sed 's/^/    /' "$T/stderr" | head -5 >&2; fail "'deployer -targets web,api,worker' with no environment variables exited $(cat "$T/rc"), want 0."; }
want=$'region: local\nstrategy: rolling\nbackoff: 200ms 400ms 800ms\nstep 1: web\nstep 2: api\nstep 3: worker'
[ "$(cat "$T/stdout")" = "$want" ] || fail "with no environment, deployer printed:
$(sed 's/^/    /' "$T/stdout")
  want:
$(echo "$want" | sed 's/^/    /')"

ARGS=(-targets web,api -strategy canary); run DEPLOYER_REGION=eu-west-1
want=$'region: eu-west-1\nstrategy: canary\nbackoff: 200ms 400ms 800ms\nstep 1: web (canary)\nstep 2: api'
[ "$(cat "$T/stdout")" = "$want" ] || fail "with DEPLOYER_REGION=eu-west-1 and -strategy canary, deployer printed:
$(sed 's/^/    /' "$T/stdout")
  want:
$(echo "$want" | sed 's/^/    /')"

ARGS=(-targets web -region us-east-2 -strategy all-at-once); run DEPLOYER_REGION=eu-west-1
head -1 "$T/stdout" | grep -qx 'region: us-east-2' || fail "-region must win over DEPLOYER_REGION; got '$(head -1 "$T/stdout")'."

ARGS=(-targets web -strategy blue-green); run
[ "$(cat "$T/rc")" = 2 ] && grep -q 'blue-green' "$T/stderr" \
    || fail "an unknown strategy must exit 2 and name it on stderr; got exit $(cat "$T/rc")."

ARGS=(-targets web -check 127.0.0.1:1); run
[ "$(cat "$T/rc")" = 3 ] && grep -qx 'check 127.0.0.1:1: down' "$T/stdout" \
    || fail "-check against a closed port must print 'check 127.0.0.1:1: down' and exit 3; got exit $(cat "$T/rc")."

if command -v python3 >/dev/null 2>&1; then
    port=$(( 20000 + RANDOM % 20000 ))
    python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 &
    PYPID=$!
    if wait_for 10 check_port 127.0.0.1 "$port"; then
        ARGS=(-targets web -check "127.0.0.1:$port"); run
        [ "$(cat "$T/rc")" = 0 ] && grep -qx "check 127.0.0.1:$port: up" "$T/stdout" \
            || fail "-check against an open port must print 'check 127.0.0.1:$port: up' and exit 0; got exit $(cat "$T/rc")."
    else
        info "skipped the open-port check: the test listener did not start"
    fi
else
    info "skipped the open-port check: python3 is not installed"
fi

pass "every module builds alone and in the workspace, retry is v2, and the deployer runs anywhere."
