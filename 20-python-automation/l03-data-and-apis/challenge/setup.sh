#!/usr/bin/env bash
# 1. creates .venv/ with the pinned requirements (network needed the first time)
# 2. starts the fake inventory API on 127.0.0.1:$M20_L03_PORT (default 18320) in the
#    background; its PID, token and log are in .run/. teardown.sh stops it.
# 3. copies starter/ to work/ (never overwrites an existing work/)
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
PORT=${M20_L03_PORT:-18320}

m20_venv_create "$DRILL_DIR/requirements.txt"

RUN="$DRILL_DIR/.run"
mkdir -p "$RUN"
if [ -f "$RUN/fakeapi.pid" ] && kill -0 "$(cat "$RUN/fakeapi.pid")" 2>/dev/null; then
    echo "fake API already running (PID $(cat "$RUN/fakeapi.pid")) on 127.0.0.1:$(cat "$RUN/port")"
else
    check_port 127.0.0.1 "$PORT" && unrunnable "something is already listening on 127.0.0.1:$PORT. Set M20_L03_PORT to a free port."
    [ -s "$RUN/token" ] || python3 -c 'import secrets; print("tok_" + secrets.token_hex(16))' >"$RUN/token"
    chmod 600 "$RUN/token"
    echo "$PORT" >"$RUN/port"
    nohup python3 "$DRILL_DIR/fakeapi.py" --port "$PORT" --token-file "$RUN/token" >"$RUN/fakeapi.log" 2>&1 &
    echo $! >"$RUN/fakeapi.pid"
    wait_for 10 check_port 127.0.0.1 "$PORT" || { cat "$RUN/fakeapi.log" >&2; unrunnable "the fake API did not start."; }
    echo "fake API running on http://127.0.0.1:$PORT (PID $(cat "$RUN/fakeapi.pid"))"
fi

if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter copied to work/."
fi
cat <<MSG

Try it:
  export INVENTORY_TOKEN=\$(cat .run/token)
  .venv/bin/python work/invreport.py --api http://127.0.0.1:$PORT --policy work/policy.yaml --out /tmp/report.json
MSG
