#!/usr/bin/env bash
# l03 setup: namespace m22-l03 with the memory tier's LimitRange and the nightly-report
# Job, as the team deployed it. Copies starter/answers.json to work/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m22-l03
M="$DRILL_DIR/manifests"
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
kc -n "$NS" create configmap report-app --from-file=report.py="$M/report.py" >/dev/null
kc apply -f "$M/report.yaml" >/dev/null
mkdir -p "$DRILL_DIR/work"
[ -f "$DRILL_DIR/work/answers.json" ] || cp "$DRILL_DIR/starter/answers.json" "$DRILL_DIR/work/answers.json"
cat <<MSG

Job nightly-report is running in $NS. Give it a minute, then:

  kubectl --context k3d-practice -n $NS get pods -w
  kubectl --context k3d-practice -n $NS logs job/nightly-report

Answer in work/answers.json; fix the Job; ./verify.sh.
MSG
