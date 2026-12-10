#!/usr/bin/env bash
# l04 verify: grades your CI gate and your chart test by what they catch.
#
#   1. work/ci.sh must pass the chart as shipped, and fail each of six broken copies of it
#      (verify.sh makes them in a temp dir: a template error, a schema error, a removed API
#      version, and three behaviour regressions). It never reads ci.sh or your tests.
#   2. `helm test` must pass on a healthy install (twice, leaving no test pod behind) and
#      fail on an install whose Service doesn't reach the pods (leaving the failed pod).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
require_cmd jq
require_cmd python3
NS=m23-l04
REL=ratings
CHART="$DRILL_DIR/chart/ratings"
CI="$DRILL_DIR/work/ci.sh"
hc() { helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" "$@"; }
kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
[ -x "$CI" ] || fail "work/ci.sh is missing or not executable. Run ./setup.sh, or chmod +x work/ci.sh."

# The chart's own templates are the thing under test: verify.sh breaks copies of them on
# purpose, so they must be as shipped. Add tests under tests/ or templates/tests/ (and
# ci/ values files) as you like.
sum=$(cd "$CHART" && for f in Chart.yaml values.yaml templates/_helpers.tpl templates/deployment.yaml \
      templates/ingress.yaml templates/pdb.yaml templates/service.yaml; do sha256sum "$f" 2>/dev/null; done | sha256sum | cut -d' ' -f1)
[ "$sum" = 791f504a995f82504059a08bf6c64726ec4046ef968d25973e4b0539bfa076de ] \
    || fail "chart/ratings has changes outside tests/, templates/tests/ and ci/. Put Chart.yaml, values.yaml and the other templates back as shipped (git checkout -- chart/ratings)."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAILS=()

# mutant <name> <file under the chart> <old text> <new text>: a broken copy in $TMP/<name>
mutant() {
    rm -rf "${TMP:?}/$1"; cp -r "$CHART" "$TMP/$1"
    python3 -I - "$TMP/$1/$2" "$3" "$4" <<'PY' || unrunnable "verify.sh could not build mutant $1 (is $2 as shipped?)."
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
}
run_ci() { # run_ci <chart dir> -> CI_RC, CI_OUT
    CI_OUT=$(cd "$DRILL_DIR" && timeout 300 "$CI" "$1" 2>&1); CI_RC=$?
}

# ---- 1. the gate --------------------------------------------------------------------------
info "ci.sh on the chart as shipped"
rm -rf "$TMP/pristine"; cp -r "$CHART" "$TMP/pristine"
run_ci "$TMP/pristine"
[ $CI_RC -eq 0 ] || fail "work/ci.sh rejects the chart as shipped (exit $CI_RC). A gate that fails good charts gets disabled. Last lines: $(tail -3 <<<"$CI_OUT" | tr '\n' ' ')"

mutant syntax       templates/service.yaml    'port: {{ .Values.service.port }}' 'port: {{ .Values.service.port }'
mutant schema       templates/deployment.yaml 'containerPort: 8080' 'containerPort: "8080"'
mutant removed-api  templates/pdb.yaml        'apiVersion: policy/v1' 'apiVersion: policy/v1beta1'
mutant no-pdb       templates/pdb.yaml        'gt (int .Values.replicaCount) 1' 'gt (int .Values.replicaCount) 2'
mutant no-tls       templates/ingress.yaml    'if .Values.ingress.tls.enabled' 'if .Values.ingress.tls.enable'
mutant root         templates/deployment.yaml 'runAsNonRoot: true' 'runAsNonRoot: false'

declare -A WHAT=(
    [syntax]="a template that doesn't parse (service.yaml)"
    [schema]="a containerPort rendered as a string (fails the Kubernetes schema)"
    [removed-api]="the PDB on policy/v1beta1 (removed in Kubernetes 1.25)"
    [no-pdb]="a PodDisruptionBudget that disappears at the default 2 replicas"
    [no-tls]="an Ingress that drops its tls block when ingress.tls.enabled is true"
    [root]="pods that may run as root (runAsNonRoot: false)"
)
for m in syntax schema removed-api no-pdb no-tls root; do
    info "ci.sh on a copy with ${WHAT[$m]}"
    run_ci "$TMP/$m"
    [ $CI_RC -ne 0 ] || FAILS+=("ci.sh passed a chart with ${WHAT[$m]}")
done
if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "the gate let ${#FAILS[@]} of 6 broken charts through (above)."
fi

# ---- 2. helm test -------------------------------------------------------------------------
test_pods() { # test_pods <phase> -> names of chart test pods in that phase
    kc -n "$NS" get pods -o json | jq -r --arg ph "$1" \
        '.items[] | select((.metadata.annotations["helm.sh/hook"] // "") | split(",") | index("test")) | select(.status.phase == $ph) | .metadata.name'
}
info "installing $REL and running helm test"
hc uninstall "$REL" --wait >/dev/null 2>&1 || true
kc -n "$NS" delete pods --all --wait=true >/dev/null 2>&1 || true
OUT=$(hc install "$REL" "$TMP/pristine" --wait --timeout 120s 2>&1) || fail "helm install of the chart failed: $(tail -2 <<<"$OUT")"
for i in 1 2; do
    OUT=$(hc test "$REL" --timeout 90s 2>&1) \
        || fail "helm test (run $i) fails on a healthy release: $(grep -iE 'error|failed' <<<"$OUT" | head -2 | tr '\n' ' ')"
done
grep -qE '^TEST SUITE: +[^ ]' <<<"$OUT" && ! grep -q 'TEST SUITE:     None' <<<"$OUT" \
    || fail "helm test ran no tests on the healthy release."
left=$(test_pods Succeeded)
[ -z "$left" ] || fail "passing test pods are left behind after helm test: $(echo $left). Clean up after success."

info "breaking the Service (targetPort -> 9090) and running helm test again"
mutant badsvc templates/service.yaml 'targetPort: http' 'targetPort: 9090'
OUT=$(hc upgrade "$REL" "$TMP/badsvc" --wait --timeout 120s 2>&1) || fail "helm upgrade to the broken-Service copy failed: $(tail -2 <<<"$OUT")"
if OUT=$(hc test "$REL" --timeout 90s 2>&1); then
    fail "helm test PASSES although the Service sends traffic to a port nothing listens on. Your test must fail when users can't reach the app."
fi
failed=$(test_pods Failed)
[ -n "$failed" ] || fail "helm test failed, but no failed test pod was kept for debugging (its logs are the evidence)."

hc uninstall "$REL" --wait >/dev/null 2>&1 || true
kc -n "$NS" delete pods --all --wait=false >/dev/null 2>&1 || true
pass "ci.sh passes the good chart and stops all 6 broken ones; helm test passes when healthy, fails when the Service is broken, and cleans up only after success"
