#!/usr/bin/env bash
# Objective pass/fail for c8-terraform-secret-in-logs. No self-grading.
#
# Asserts the SYMPTOM is gone the way CI sees it: the *.tf files are copied into
# an empty directory and run through init, plan, apply, `terraform output` and a
# second plan, capturing everything a pipeline log would capture. The generated
# database password must appear in none of it.
#
# The requirements must still hold, because deleting the output or the file also
# stops the leak: `terraform output -raw db_url` still returns the full
# connection string, and out/db.env still carries it - readable by its owner only.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."

CLEAN=$(mktemp -d)
trap 'rm -rf "$CLEAN"' EXIT
( cd "$DRILL_DIR" && find . -name '*.tf' -not -path './.terraform/*' -print0 \
    | xargs -0 -I{} cp --parents {} "$CLEAN" )
tf() { terraform -chdir="$CLEAN" "$@" -no-color; }
LOG=$CLEAN/.ci-log

info "pipeline run in $CLEAN: init, plan, apply, output, plan..."
tf init -input=false >"$CLEAN/.init" 2>&1 || fail "terraform init fails on a clean tree."
{ tf plan -input=false; } >>"$LOG" 2>&1 || fail "terraform plan fails on a clean tree: $(grep -m1 'Error:' "$LOG" | sed 's/^[│ ]*//')"
{ tf apply -input=false -auto-approve; } >>"$LOG" 2>&1 || fail "terraform apply fails on a clean tree: $(grep -m1 'Error:' "$LOG" | sed 's/^[│ ]*//')"
{ tf output; } >>"$LOG" 2>&1
tf plan -input=false -detailed-exitcode >"$CLEAN/.plan2" 2>&1
case $? in
    0) ;;
    2) fail "the follow-up plan is not clean." ;;
    *) fail "the follow-up plan errors." ;;
esac
cat "$CLEAN/.plan2" >>"$LOG"

url=$(tf output -raw db_url 2>/dev/null)
case "$url" in
    postgres://payments:*@db.payments.internal:5432/payments) ;;
    *) fail "terraform output -raw db_url no longer returns the connection string. The deploy job needs it." ;;
esac
pw=${url#postgres://payments:}; pw=${pw%%@*}
[ ${#pw} -ge 16 ] || fail "the database password is shorter than 16 characters."

grep -qF -- "$pw" "$LOG" && fail "the database password still appears in the pipeline log ($(grep -cF -- "$pw" "$LOG") line(s) of plan/apply/output)."

env=$CLEAN/out/db.env
[ -f "$env" ] || fail "out/db.env is not created. The app reads its connection string from it."
grep -qxF "DATABASE_URL=$url" "$env" || fail "out/db.env does not carry DATABASE_URL=<the connection string>."
mode=$(stat -c '%a' "$env")
[ $(( 8#$mode & 8#077 )) -eq 0 ] || fail "out/db.env is mode $mode: other users on the host can read the password. Owner only."
pass "the password stays out of the pipeline log, and the app and deploy job still get the connection string."
