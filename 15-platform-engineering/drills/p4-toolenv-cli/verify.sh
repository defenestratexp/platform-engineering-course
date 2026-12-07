#!/usr/bin/env bash
# Objective pass/fail for p4-toolenv-cli. Builds your launcher from $TOOLENV_DIR and runs it
# in scratch projects against the fake tool images from setup.sh. Checks behaviour only.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../lib/sdk.sh"
require_docker
require_cmd python3
docker image inspect toolenv-test/fake:1.0.0 toolenv-test/fake:1.1.0 >/dev/null 2>&1 \
    || unrunnable "fake images missing: run ./setup.sh first."
[ -d "$TOOLENV_DIR" ] || unrunnable "no $TOOLENV_DIR. Create your launcher there, or export TOOLENV_DIR."

W=$(scratch_copy "$TOOLENV_DIR" src)
if [ -f "$W/Makefile" ] && grep -q '^build:' "$W/Makefile"; then
    step "make build" make -C "$W" build
    BIN="$W/bin/toolenv"
else
    BIN="$W/toolenv"
fi
[ -x "$BIN" ] || unrunnable "no executable at ${BIN#$W/} (make build must produce bin/toolenv, or put an executable toolenv at the repo root)."

export TOOLENV_AUDIT_LOG="$SDK_TMP/audit.jsonl" USER=verify-user
unset TOOLENV_ENV
P="$SDK_TMP/proj"; mkdir -p "$P/infra/net"
cat > "$P/.toolenv" <<'T'
# pinned tool images for this repo
terraform=toolenv-test/fake:1.0.0
kubectl = toolenv-test/fake:1.1.0
floating=toolenv-test/fake:latest
bare=toolenv-test/fake
T
OUT="$SDK_TMP/out"; RUNS=0
tv() { # tv <dir> <args...> ; sets RC, output in $OUT (stdout) and $OUT.err
    local d=$1; shift
    (cd "$d" && "$BIN" "$@" </dev/null >"$OUT" 2>"$OUT.err"); RC=$?
}
expect_rc() { [ "$RC" -eq "$1" ] || { sed 's/^/    /' "$OUT" "$OUT.err" >&2; fail "$2: exit $RC, want $1."; }; }
audit_last() { tail -n 1 "$TOOLENV_AUDIT_LOG" 2>/dev/null; }
audit_is() { # audit_is <result> <exit> <tool> <what>
    python3 - "$TOOLENV_AUDIT_LOG" "$RUNS" "$@" <<'PY' || fail "audit log, after: $4"
import json, re, sys
path, runs, result, code, tool, what = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4]), sys.argv[5], sys.argv[6]
try:
    lines = open(path).read().splitlines()
except FileNotFoundError:
    sys.exit(print(f"  no audit log at $TOOLENV_AUDIT_LOG after: {what}", file=sys.stderr) or 1)
if len(lines) != runs:
    sys.exit(print(f"  {len(lines)} audit lines after {runs} 'run' calls (one line per run attempt, nothing else)", file=sys.stderr) or 1)
try:
    e = json.loads(lines[-1])
except ValueError:
    sys.exit(print(f"  last audit line is not JSON: {lines[-1][:120]}", file=sys.stderr) or 1)
need = {"time": str, "user": str, "tool": str, "args": list, "image": str, "cwd": str, "env": str,
        "result": str, "exit": int, "toolenv_version": str}
for k, t in need.items():
    if not isinstance(e.get(k), t):
        sys.exit(print(f"  audit field {k!r} missing or not {t.__name__}: {e}", file=sys.stderr) or 1)
if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z", e["time"]):
    sys.exit(print(f"  audit time {e['time']!r} is not RFC 3339 UTC (…Z)", file=sys.stderr) or 1)
bad = [(k, e[k], v) for k, v in (("result", result), ("exit", code), ("tool", tool), ("user", "verify-user")) if e[k] != v]
if bad:
    sys.exit(print(f"  audit line after {what}: " + ", ".join(f"{k}={g!r} want {w!r}" for k, g, w in bad), file=sys.stderr) or 1)
PY
}

# version
tv "$P" version; expect_rc 0 "toolenv version"
grep -qE '^toolenv [0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' "$OUT" || fail "'toolenv version' printed '$(head -c 80 "$OUT")', want 'toolenv X.Y.Z'."
TV=$(sed 's/^toolenv //' "$OUT")
info "ok: version $TV"

# pinned image, project root found from a subdirectory, cwd mapped, args kept intact
RUNS=$((RUNS+1)); tv "$P/infra/net" run terraform plan -var 'name=a b' '-out=x;y' '$HOME'
expect_rc 0 "run terraform plan from infra/net"
grep -qxF 'fake terraform 1.0.0 pwd=/work/infra/net args=[plan] [-var] [name=a b] [-out=x;y] [$HOME] ' "$OUT" \
    || { cat "$OUT" >&2; fail "run terraform: want the 1.0.0 image, /work/infra/net as the working dir, and the args passed through untouched."; }
audit_is ok 0 terraform "run terraform plan"
python3 -c 'import json,sys; e=json.loads(open(sys.argv[1]).read().splitlines()[-1]); assert e["args"]==["plan","-var","name=a b","-out=x;y","$HOME"], e["args"]; assert e["image"]=="toolenv-test/fake:1.0.0", e["image"]; assert e["toolenv_version"]==sys.argv[2], e["toolenv_version"]' "$TOOLENV_AUDIT_LOG" "$TV" \
    || fail "audit line for run terraform: args must be the exact argv, image as configured, toolenv_version as printed by 'version'."
info "ok: pinned image, subdirectory, args, audit"

RUNS=$((RUNS+1)); tv "$P" run kubectl get pods; expect_rc 0 "run kubectl"
grep -q '^fake kubectl 1.1.0 pwd=/work args=\[get\] \[pods\]' "$OUT" || { cat "$OUT" >&2; fail "run kubectl: '.toolenv' pins kubectl to 1.1.0 ('kubectl = ...', spaces allowed)."; }
info "ok: per-tool pins"

# unpinned images are refused
for t in floating bare; do
    RUNS=$((RUNS+1)); tv "$P" run $t plan; expect_rc 3 "run $t (image $( [ $t = floating ] && echo ':latest' || echo 'with no tag'))"
    grep -q 'fake' "$OUT" && fail "run $t: the unpinned image ran."
    audit_is refused 3 $t "run $t"
done
info "ok: :latest and untagged images refused"

# not configured
RUNS=$((RUNS+1)); tv "$P" run helm list; expect_rc 4 "run helm (not in .toolenv)"; audit_is error 4 helm "run helm"
mkdir -p "$SDK_TMP/empty"; RUNS=$((RUNS+1)); tv "$SDK_TMP/empty" run terraform plan; expect_rc 4 "run with no .toolenv anywhere above"
audit_is error 4 terraform "run with no .toolenv"
info "ok: unconfigured tools"

# the tool's exit code is the launcher's exit code
RUNS=$((RUNS+1)); tv "$P" run terraform fail; expect_rc 7 "run terraform fail (the tool exits 7)"; audit_is error 7 terraform "a failing tool"
info "ok: exit code passthrough"

# safety gate
RUNS=$((RUNS+1)); tv "$P" run terraform apply; expect_rc 0 "terraform apply with TOOLENV_ENV unset (not prod: no gate)"
export TOOLENV_ENV=prod
for a in apply destroy; do
    RUNS=$((RUNS+1)); tv "$P" run terraform $a -auto-approve; expect_rc 6 "TOOLENV_ENV=prod terraform $a with no --yes and no terminal"
    grep -q fake "$OUT" && fail "prod $a without --yes: the tool ran."
    audit_is blocked 6 terraform "blocked prod $a"
done
RUNS=$((RUNS+1)); tv "$P" run kubectl delete pod x; expect_rc 6 "TOOLENV_ENV=prod kubectl delete with no --yes"
RUNS=$((RUNS+1)); tv "$P" run terraform plan; expect_rc 0 "TOOLENV_ENV=prod terraform plan (read-only: no gate)"
RUNS=$((RUNS+1)); tv "$P" run --yes terraform apply; expect_rc 0 "TOOLENV_ENV=prod run --yes terraform apply"
grep -q '^fake terraform 1.0.0 pwd=/work args=\[apply\] $' "$OUT" || { cat "$OUT" >&2; fail "with --yes, apply must run, and --yes must not reach the tool."; }
python3 -c 'import json,sys; e=json.loads(open(sys.argv[1]).read().splitlines()[-1]); assert e["env"]=="prod" and e["result"]=="ok", e' "$TOOLENV_AUDIT_LOG" \
    || fail "audit line for the confirmed prod apply must have env=prod, result=ok."
unset TOOLENV_ENV
info "ok: prod safety gate"

# a pin change is just an edit to .toolenv: no new launcher needed
sed -i 's#^terraform=.*#terraform=toolenv-test/fake:1.1.0#' "$P/.toolenv"
RUNS=$((RUNS+1)); tv "$P" run terraform version; expect_rc 0 "run terraform after bumping the pin"
grep -q '^fake terraform 1.1.0 ' "$OUT" || fail "after changing the pin in .toolenv to 1.1.0, the 1.0.0 image still ran."
info "ok: pin bump"
pass "pinned, gated, audited, and the exit codes are a contract."
