#!/usr/bin/env bash
# Objective pass/fail for j1-secret-in-docker-inspect. No self-grading.
#
# Asserts the SYMPTOM is gone: anyone who can talk to the Docker daemon can no
# longer read the database password, and the service still works.
#   - ledger-sync can still query the database
#   - the password is not in `docker inspect` for either container
#   - it is not in `docker compose config`
#   - it is not anywhere in the sync image: config, build history, or layer contents
#   - no container or image carries a *PASSWORD* variable holding a literal value
#     (so changing the value in place, still as plain env, does not pass)
# env_file / .env interpolation fail here on purpose: they move where you TYPE the
# password, not where it ends up.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
cd "$DRILL_DIR"

PW='Wint3r-Harbor-7731'

assert_dc_running db
assert_dc_running sync
dc_exec sync /usr/local/bin/sync.sh check </dev/null 2>/dev/null | grep -q 'ledger-sync ok' \
    || fail "ledger-sync can no longer query the database. The leak has to close without breaking the service."

for svc in db sync; do
    cid=$(docker compose ps -q "$svc")
    docker inspect "$cid" | grep -qF "$PW" \
        && fail "'docker inspect' on the $svc container still shows the password."
    # A literal value in any *PASSWORD* variable is the same leak with a new value.
    docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$cid" \
        | grep -E '^[A-Z_]*PASSWORD[A-Z_]*=' | grep -vE '^[A-Z_]*_FILE=' | grep -q . \
        && fail "the $svc container still has a password in a plain environment variable."
done

docker compose config 2>/dev/null | grep -qF "$PW" \
    && fail "'docker compose config' still renders the password."

img=$(docker inspect -f '{{.Image}}' "$(docker compose ps -q sync)")
docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$img" \
    | grep -E '^[A-Z_]*PASSWORD[A-Z_]*=' | grep -vE '^[A-Z_]*_FILE=' | grep -q . \
    && fail "the sync image still sets a password variable in its config."
docker history --no-trunc "$img" | grep -qF "$PW" \
    && fail "the password is still in the sync image's build history."
docker save "$img" | grep -aqF "$PW" \
    && fail "the password is still inside the sync image (its layers or config)."

pass "the password is out of inspect, compose config and the image, and ledger-sync still works."
