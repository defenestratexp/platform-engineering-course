#!/usr/bin/env bash
# Objective pass/fail for c7-terraform-invalid-for-each. No self-grading.
#
# Asserts the SYMPTOM is gone, in both places it shows:
#   1. HERE: refunds is onboarded, all four config files exist, the plan is clean,
#      and the three files that were already live were never replaced (same
#      names, same inode, same mtime as after setup).
#   2. A CLEAN TREE: only the *.tf files, no state, init + plan with no -target.
#      That is what a new environment or a DR rebuild sees, and it is where a
#      "-target the suffixes first" workaround still fails.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
[ -d "$DRILL_DIR/.terraform" ] && [ -f "$DRILL_DIR/.drill-baseline" ] || unrunnable "not initialised - run ./setup.sh first."
CLEAN=$(mktemp -d)
trap 'rm -rf "$CLEAN" "$DRILL_DIR"/.verify.*' EXIT
tf() { terraform -chdir="$DRILL_DIR" "$@" -no-color; }

# ---- the existing deployment
while read -r name inode mtime; do
    f="$DRILL_DIR/$name"
    [ -f "$f" ] || fail "$name is gone. It belongs to a running service; its name must not change."
    [ "$(stat -c '%i %Y' "$f")" = "$inode $mtime" ] \
        || fail "$name was re-created. Terraform destroyed and replaced a live service's config instead of keeping it."
done < "$DRILL_DIR/.drill-baseline"

ls "$DRILL_DIR"/out/refunds-*.conf >/dev/null 2>&1 || fail "there is no out/refunds-<suffix>.conf yet. refunds is not onboarded."
n=$(ls "$DRILL_DIR"/out/*.conf 2>/dev/null | wc -l)
[ "$n" -eq 4 ] || fail "expected 4 service config files in out/, found $n."
grep -qx 'service = refunds' "$DRILL_DIR"/out/refunds-*.conf || fail "the refunds config file does not say 'service = refunds'."

tf plan -input=false -lock=false -detailed-exitcode >"$DRILL_DIR/.verify.log" 2>&1
case $? in
    0) ;;
    2) fail "the plan here is not clean - apply your change, then run verify again." ;;
    *) fail "terraform plan errors here: $(grep -m1 'Error:' "$DRILL_DIR/.verify.log" | sed 's/^[│ ]*//')" ;;
esac

# ---- a clean tree
( cd "$DRILL_DIR" && find . -name '*.tf' -not -path './.terraform/*' -print0 \
    | xargs -0 -I{} cp --parents {} "$CLEAN" )
info "clean tree in $CLEAN: init + plan, no state, no -target..."
terraform -chdir="$CLEAN" init -input=false -no-color >"$CLEAN/.log" 2>&1 || fail "terraform init fails on a clean tree."
terraform -chdir="$CLEAN" plan -input=false -no-color >"$CLEAN/.log" 2>&1 \
    || fail "plan fails on a clean tree (a new environment): $(grep -m1 'Error:' "$CLEAN/.log" | sed 's/^[│ ]*//')"
pass "refunds is onboarded without touching the live configs, and the config plans from scratch."
