#!/usr/bin/env bash
# Objective pass/fail for a1-compose-service-dns. No self-grading.
#
# Asserts the SYMPTOM is gone: orders-api can reach the database by name.
# Any viable fix passes - a shared network, a network alias, or moving either
# service. It deliberately checks that the NAME resolves, so hardcoding the
# container IP does not pass.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_compose
assert_dc_running api
assert_dc_resolves api db "That is the fault - it was never a refused connection."
assert_cmd "'db' resolves now, but the database is not accepting connections on 5432." \
    dc_exec api pg_isready -h db -p 5432 -t 5
pass "orders-api resolves 'db' and the database accepts connections."
