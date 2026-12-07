#!/usr/bin/env bash
# Objective pass/fail for i1-tls-missing-intermediate. No self-grading.
#
# Asserts the SYMPTOM is gone: a client that trusts ONLY the root CA can verify the
# server. The verifying client here has nothing cached and does not fetch missing
# certificates, which is exactly the client that was failing. It trusts a private copy
# of the root taken at setup, so adding the intermediate to trust/ does not pass, and
# neither does turning verification off anywhere.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
require_cmd openssl
require_cmd curl
cd "$DRILL_DIR"
ROOT="$DRILL_DIR/.drill/root.pem"
[ -f "$ROOT" ] || unrunnable "run ./setup.sh first."

dc_running api || fail "nginx is not running - read 'docker compose logs api' for why."
wait_for 10 check_port 127.0.0.1 9443 || fail "nothing is listening on 127.0.0.1:9443 - is nginx up? Check 'docker compose logs api'."

out=$(openssl s_client -connect 127.0.0.1:9443 -servername api.drill.test \
        -CAfile "$ROOT" -verify_hostname api.drill.test -verify_return_error </dev/null 2>&1)
grep -q 'Verify return code: 0 (ok)' <<<"$out" || {
    info "$(grep -m1 -E 'verify error|Verify return code' <<<"$out")"
    fail "a client that trusts only the root still cannot verify api.drill.test."
}

code=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$ROOT" \
        --resolve api.drill.test:9443:127.0.0.1 https://api.drill.test:9443/health)
[ "$code" = 200 ] || fail "TLS verifies, but https://api.drill.test:9443/health returned $code."

pass "clients that trust only the root can verify api.drill.test, and /health answers."
