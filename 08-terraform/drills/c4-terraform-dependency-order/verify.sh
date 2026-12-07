#!/usr/bin/env bash
# Objective pass/fail for c4-terraform-dependency-order. No self-grading.
#
# Asserts the SYMPTOM is gone: the config works from a CLEAN tree, the way CI
# runs it. verify copies only the *.tf files into an empty temporary directory -
# no generated/, no state - then inits, applies, and plans again. Anything left
# lying around in this directory cannot help, so committing the generated file
# or running a targeted apply first does not pass.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."

CLEAN=$(mktemp -d)
trap 'rm -rf "$CLEAN"' EXIT
( cd "$DRILL_DIR" && find . -name '*.tf' -not -path './.terraform/*' -print0 \
    | xargs -0 -I{} cp --parents {} "$CLEAN" )
tf() { terraform -chdir="$CLEAN" "$@" -no-color; }

info "fresh checkout in $CLEAN: init, apply, plan..."
tf init -input=false >"$CLEAN/.verify.log" 2>&1 || fail "terraform init fails on a clean tree."
tf apply -input=false -auto-approve >"$CLEAN/.verify.log" 2>&1 \
    || fail "apply fails on a clean tree, which is what CI sees: $(grep -m1 'Error:' "$CLEAN/.verify.log" | sed 's/^[│ ]*//')"
tf plan -input=false -detailed-exitcode >"$CLEAN/.verify.log" 2>&1
case $? in
    0) ;;
    2) fail "apply works on a clean tree, but the next plan is not clean." ;;
    *) fail "the follow-up plan errors on a clean tree." ;;
esac
assert_file_contains "$CLEAN/generated/app.yaml" '^payments_endpoint: https://payments\.[a-z0-9-]+\.internal:8443$' \
    "The app config must still carry the discovered endpoint."
pass "a clean checkout applies first time, and the follow-up plan is clean."
