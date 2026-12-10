#!/usr/bin/env bash
# l06 teardown: removes the admission policy and binding labelled course-lesson=m21-l06
# and any namespaces verify.sh left behind. Your work/ is kept.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
sel=course=platform-engineering,course-lesson=m21-l06
kc delete validatingadmissionpolicybinding -l "$sel" --ignore-not-found
kc delete validatingadmissionpolicy -l "$sel" --ignore-not-found
kc delete namespace m21-l06-enforced m21-l06-approved m21-l06-open --ignore-not-found --wait=true
echo "m21-l06 policy objects removed (work/ kept; delete it yourself to start over)."
