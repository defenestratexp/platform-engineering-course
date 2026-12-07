#!/usr/bin/env bash
# Objective pass/fail for p6-tf-module-policy. Runs YOUR checker,
# $TF_MODULES_DIR/scripts/check-modules.py (or .sh), against hidden module libraries built
# by gen.py and compares the sha256 of its output and exit code with the hashes below.
# Then runs it on the real aws/modules and spot-checks one known finding.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../lib/sdk.sh"
require_cmd python3
PROG=""
for p in "$TF_MODULES_DIR/scripts/check-modules.py" "$TF_MODULES_DIR/scripts/check-modules.sh"; do [ -f "$p" ] && PROG=$p && break; done
[ -n "$PROG" ] || unrunnable "no scripts/check-modules.py or .sh in $TF_MODULES_DIR (export TF_MODULES_DIR)."
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" --program "$PROG" <<'HASHES' || exit $?
clean 19eaf43821a7660ec323a87c8457bf74823beb296c39f5e01aa8a683aa50f061
unbounded 2c7958da6d9a2b2685d620a8bf1841bdb5ddbc13b8176755eed75c9258e7c734
multi-provider b9b48578b1d699db63e5ca5960c020eedf81754e94132c48c57f4102ea7a52df
missing 8bc04bd79de86bcbd70aeeb2b0310d18edc52d0887b9ee2a892bd89fd15c7dcb
required-version 7cb855c7086a9f78aa7d062038a2fbdd96811c7205f5fa9a6cc737d2a195a207
provider-block 295f72f9bc04c70c12dcd4650bb2b06c45a82b30f5aaf6473a6e109d4eafc6b4
variables 51ee465bd9fa4040ba82ce064509c0d706f87ed2e5aebb4310b557bc5a197e78
comments c661642aae3e5188e46743c1351eb3d409a17ed733879cf775884f3b67d19514
many c8b902c346eee7c5acb3b146485a25fff301a40c2677df6d2af1953f5bf6b3fe
HASHES

# The real library: the checker must run cleanly on it (exit 0 or 1, every line well formed),
# and agree with a plain grep on one module.
REAL="$TF_MODULES_DIR/aws/modules"
[ -d "$REAL" ] || unrunnable "no $REAL."
case $PROG in *.sh) runner=bash ;; *) runner=python3 ;; esac
out=$(cd "$TF_MODULES_DIR" && timeout 30 $runner "$PROG" aws/modules); rc=$?
[ $rc -le 1 ] || fail "on the real aws/modules your checker exited $rc."
bad=$(printf '%s\n' "$out" | grep -vE '^[a-z0-9-]+: [a-z-]+(:[A-Za-z0-9_.-]+)?$' | grep -v '^$' | head -3)
[ -z "$bad" ] || fail "malformed lines on the real library: $bad"
if grep -qE 'version *= *">= *5\.0\.0"' "$REAL/vpc/versions.tf"; then
    printf '%s\n' "$out" | grep -qx 'vpc: provider-unbounded:aws' || fail "vpc/versions.tf still says '>= 5.0.0', and your checker didn't flag it."
fi
info "real aws/modules: $(printf '%s\n' "$out" | grep -c . ) findings, exit $rc"
info "$(printf '%s\n' "$out" | sed -E 's/^[^:]+: ([a-z-]+).*/\1/' | grep . | sort | uniq -c | tr '\n' ';')"
pass "the policy checker matches every hidden case and runs on the real library."
