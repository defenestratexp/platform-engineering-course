#!/usr/bin/env bash
# Objective pass/fail for c2-terraform-perpetual-diff. No self-grading.
#
# Asserts the SYMPTOM is gone: after an apply, the plan is clean and STAYS clean
# across two runs, while both files still say what they must say. Deleting the
# provisioner or the timestamp outright makes the plan clean but drops a
# requirement, so it fails.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
[ -d "$DRILL_DIR/.terraform" ] || unrunnable "not initialised - run ./setup.sh first."
tf() { terraform -chdir="$DRILL_DIR" "$@"; }
trap 'rm -f "$DRILL_DIR"/.verify.*' EXIT

info "applying the current config once..."
tf apply -input=false -auto-approve >"$DRILL_DIR/.verify.log" 2>&1 \
    || fail "terraform apply errors - see: terraform apply"

for run in 1 2; do
    sleep 2   # long enough for anything clock-driven to change
    tf plan -input=false -lock=false -detailed-exitcode >"$DRILL_DIR/.verify.log" 2>&1
    case $? in
        0) ;;
        2) fail "plan run $run still proposes changes straight after an apply - see: terraform plan" ;;
        *) fail "terraform plan errors - see: terraform plan" ;;
    esac
done

assert_file_contains "$DRILL_DIR/out/motd" '^environment: production$' \
    "The runbook needs the environment line in the banner."
assert_file_contains "$DRILL_DIR/out/build-manifest.txt" \
    '^generated_at *= *[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}' \
    "Release tooling needs an RFC 3339 generated_at time in the manifest."
pass "the plan stays clean, and both files still say what they must."
