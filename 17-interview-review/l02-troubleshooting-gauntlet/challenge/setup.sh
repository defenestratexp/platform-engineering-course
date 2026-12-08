#!/usr/bin/env bash
# l02 setup: the troubleshooting gauntlet.
#   ./setup.sh [--seed N] [--faults N]      (or SEED=... FAULTS=... ./setup.sh)
# Picks FAULTS broken apps (default 5) at random from the pool in apps/, each in its own
# m17-<app> namespace, deploys them, and starts the clock. The seed is printed, so a run can
# be repeated. Don't read apps/ or this file before you've finished: it is the answer key.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3

SEED=${SEED:-}
FAULTS=${FAULTS:-5}
while [ $# -gt 0 ]; do
    case $1 in
        --seed) SEED=$2; shift 2 ;;
        --faults) FAULTS=$2; shift 2 ;;
        *) echo "usage: $0 [--seed N] [--faults N]" >&2; exit 2 ;;
    esac
done
[ -n "$SEED" ] || SEED=$(( $(date +%s) % 100000 ))
POOL=$(cd "$DRILL_DIR/apps" && ls *.yaml | sed 's/\.yaml$//' | sort | tr '\n' ' ')
NPOOL=$(echo $POOL | wc -w)
case $FAULTS in ''|*[!0-9]*) echo "--faults must be a number" >&2; exit 2 ;; esac
[ "$FAULTS" -ge 1 ] && [ "$FAULTS" -le "$NPOOL" ] || { echo "--faults must be 1-$NPOOL" >&2; exit 2; }

left=$(kc get namespaces -l m17-gauntlet=true -o name 2>/dev/null | wc -l)
if [ "$left" -gt 0 ]; then
    echo "A gauntlet is already deployed ($left namespace(s) labelled m17-gauntlet=true)." >&2
    echo "Run ./teardown.sh first for a clean start." >&2
    exit 1
fi

APPS=$(python3 -c 'import random, sys; print(" ".join(sorted(random.Random(int(sys.argv[1])).sample(sys.argv[2].split(), int(sys.argv[3])))))' "$SEED" "$POOL" "$FAULTS")

for app in $APPS; do
    if [ "$app" = batch ]; then
        # the batch pool: one worker node (not the control plane), labelled and tainted
        node=$(kc get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[0].metadata.name}')
        [ -n "$node" ] || node=$(kc get nodes -o jsonpath='{.items[0].metadata.name}')
        kc label node "$node" m17-gauntlet/pool=batch --overwrite >/dev/null
        kc taint node "$node" m17-gauntlet/pool=batch:NoSchedule --overwrite >/dev/null
    fi
    kc apply -f "$DRILL_DIR/apps/$app.yaml" >/dev/null
done

mkdir -p "$DRILL_DIR/work"
python3 - "$DRILL_DIR/work/state.json" "$SEED" "$FAULTS" "$APPS" <<'PY'
import json, sys, time
path, seed, n, apps = sys.argv[1:5]
json.dump({"seed": int(seed), "faults": int(n), "apps": apps.split(), "started": int(time.time())},
          open(path, "w"), indent=2)
PY

echo "Gauntlet deployed: seed $SEED, $FAULTS broken app(s). The clock is running."
echo
for app in $APPS; do echo "  namespace m17-$app"; done
echo
echo "Each app's definition of healthy is in README.md. Fix them all, then ./verify.sh"
