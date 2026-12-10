#!/usr/bin/env bash
# 1. creates .venv/ with the pinned requirements (network needed the first time; ~200 MB)
# 2. creates namespaces m20-l04 and m20-l04-other on k3d-practice with fixture Deployments
#    (replicas: 0, nothing is pulled or scheduled)
# 3. starts the fake Cloud Storage API on 127.0.0.1:$M20_L04_PORT (default 18340) in the
#    background; its PID and log are in .run/. teardown.sh stops it.
# 4. copies starter/ to work/ (never overwrites an existing work/)
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
PORT=${M20_L04_PORT:-18340}

require_kube
m20_venv_create "$DRILL_DIR/requirements.txt"

kc apply -f "$DRILL_DIR/manifests/namespaces.yaml" >/dev/null
kc apply -f "$DRILL_DIR/manifests/fixtures.yaml" >/dev/null
echo "namespaces m20-l04 and m20-l04-other ready on $DRILL_KUBE_CONTEXT"

RUN="$DRILL_DIR/.run"
mkdir -p "$RUN"
if [ -f "$RUN/fakegcs.pid" ] && kill -0 "$(cat "$RUN/fakegcs.pid")" 2>/dev/null; then
    echo "fake Cloud Storage already running (PID $(cat "$RUN/fakegcs.pid")) on 127.0.0.1:$(cat "$RUN/port")"
else
    check_port 127.0.0.1 "$PORT" && unrunnable "something is already listening on 127.0.0.1:$PORT. Set M20_L04_PORT to a free port."
    echo "$PORT" >"$RUN/port"
    nohup python3 "$DRILL_DIR/fakegcs.py" --port "$PORT" >"$RUN/fakegcs.log" 2>&1 &
    echo $! >"$RUN/fakegcs.pid"
    wait_for 10 check_port 127.0.0.1 "$PORT" || { cat "$RUN/fakegcs.log" >&2; unrunnable "the fake Cloud Storage API did not start."; }
    echo "fake Cloud Storage API on http://127.0.0.1:$PORT (PID $(cat "$RUN/fakegcs.pid"))"
fi

if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter copied to work/."
fi
cat <<MSG

Try it:
  .venv/bin/python work/labeler.py k8s --context $DRILL_KUBE_CONTEXT --namespace m20-l04 --owners work/owners.yaml
  STORAGE_EMULATOR_HOST=http://127.0.0.1:$PORT .venv/bin/python work/labeler.py gcs --project demo-project --owners work/owners.yaml
MSG
