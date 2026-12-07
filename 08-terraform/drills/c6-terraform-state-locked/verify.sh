#!/usr/bin/env bash
# Objective pass/fail for c6-terraform-state-locked. No self-grading.
#
# Asserts the SYMPTOM is gone: an ordinary, LOCKING `terraform plan` against the
# remote state succeeds, with no -lock=false. Any way of clearing the lock passes.
#
# It also asserts nothing was "fixed" by damage:
#   - state locking is still enabled in the backend (turning it off makes the
#     error go away and lets two applies corrupt the state)
#   - the state still holds the resources the last good run applied (deleting the
#     state object, or pointing at a fresh key, also makes the error go away)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd curl
require_docker
S3=http://127.0.0.1:18333
[ -d "$DRILL_DIR/.terraform" ] || unrunnable "not initialised - run ./setup.sh first."
curl -sf -o /dev/null "$S3/" || unrunnable "the local S3 store is not running - run ./setup.sh."
tf() { terraform -chdir="$DRILL_DIR" "$@" -no-color; }
trap 'rm -f "$DRILL_DIR"/.verify.*' EXIT

backend=$DRILL_DIR/.terraform/terraform.tfstate
grep -q '"type": *"s3"' "$backend" 2>/dev/null || fail "the working directory is no longer initialised against the S3 backend."
grep -q '"use_lockfile": *true' "$backend" || fail "state locking is turned off in the backend. The lock is a safety mechanism; clear the stale lock, keep locking."
grep -q '"key": *"payments/terraform.tfstate"' "$backend" || fail "the backend points at a different state key. The payments state is payments/terraform.tfstate."

tf plan -input=false -lock-timeout=0s -detailed-exitcode >"$DRILL_DIR/.verify.log" 2>&1
case $? in
    0|2) ;;
    *) if grep -q 'Error acquiring the state lock' "$DRILL_DIR/.verify.log"; then
           fail "a normal terraform plan still cannot acquire the state lock: $(sed -n 's/^[│ ]*\(ID\|Who\|Created\): *//p' "$DRILL_DIR/.verify.log" | tr '\n' ' ')"
       fi
       fail "terraform plan errors: $(grep -m1 'Error:' "$DRILL_DIR/.verify.log" | sed 's/^[│ ]*//')" ;;
esac

tf state list >"$DRILL_DIR/.verify.state" 2>&1 || fail "terraform state list errors: the payments state is missing or unreadable. It held what the last good run applied."
for r in local_file.release_manifest terraform_data.deploy_marker; do
    grep -qx "$r" "$DRILL_DIR/.verify.state" || fail "$r is missing from the state. The payments state has lost what the last good run applied."
done
pass "a locking plan acquires the state lock, locking is still on, and the state is intact."
