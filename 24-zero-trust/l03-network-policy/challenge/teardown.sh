#!/usr/bin/env bash
# l03 teardown: deletes the three namespaces (and with them every pod and policy).
# Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m24-l03 m24-l03-tools m24-l03-ext --ignore-not-found --wait=true >/dev/null
echo "namespaces m24-l03, m24-l03-tools and m24-l03-ext removed."
