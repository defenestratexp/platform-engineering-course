#!/usr/bin/env bash
# Grades the shipped podreaper in work/, end to end, on temporary copies:
#   1. layout and quality gates: src/podreaper/, ruff (a fixed rule set), ruff format, mypy
#      --strict, pytest
#   2. packaging: build a wheel; in a fresh venv install requirements.lock (no resolver) and
#      the wheel; pip check; the `podreaper` command and its --version; then bump the version
#      in pyproject.toml and check --version follows it
#   3. the image: docker build (with a decoy .env and .venv in the build context), then user,
#      size, entrypoint, compilers, locked versions and leaked files
#   4. the cluster: import the image into k3d, apply work/deploy/, check the CronJob's safety
#      settings and the ServiceAccount's permissions, then run a Job from the CronJob against
#      test pods and check which pods it deleted
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
m20_venv_require "$DRILL_DIR/requirements-dev.txt"
require_docker
require_cmd k3d
require_kube
kc get ns m20-l06 >/dev/null 2>&1 || unrunnable "namespace m20-l06 doesn't exist. Run ./setup.sh."
DEV="$DRILL_DIR/.venv/bin"
W="$DRILL_DIR/work"
[ -d "$W" ] || fail "work/ not found. Run ./setup.sh first."

T=$(mktemp -d)
cleanup() {
    kc -n m20-l06 delete job,pod -l m20-verify=true --ignore-not-found --wait=false >/dev/null 2>&1
    rm -rf "$T"
}
trap cleanup EXIT
show() { sed 's/^/    /' "$1" | head -n "${2:-25}" >&2; }
export PIP_DISABLE_PIP_VERSION_CHECK=1 PYTHONDONTWRITEBYTECODE=1

mkdir -p "$T/src"
( cd "$W" && tar --exclude=.venv --exclude=__pycache__ --exclude=.mypy_cache --exclude=.ruff_cache \
    --exclude=.pytest_cache --exclude=dist --exclude=build --exclude='*.egg-info' -cf - . ) | ( cd "$T/src" && tar -xf - )
S="$T/src"

# ---------------------------------------------------------------- 1. quality gates
info "1. layout, ruff, mypy --strict, pytest"
[ -f "$S/pyproject.toml" ] || fail "work/pyproject.toml is missing."
[ -f "$S/src/podreaper/__init__.py" ] || fail "use the src layout: the package must be work/src/podreaper/ (with __init__.py)."
ls "$S"/tests/test_*.py >/dev/null 2>&1 || fail "there are no tests in work/tests/."
( cd "$S" && "$DEV/ruff" check --isolated --target-version py312 --select E4,E7,E9,F,W,B,UP,I src tests ) >"$T/out" 2>&1 \
    || { show "$T/out"; fail "ruff check reports problems (rules E4,E7,E9,F,W,B,UP,I)."; }
( cd "$S" && "$DEV/ruff" format --isolated --check src tests ) >"$T/out" 2>&1 \
    || { show "$T/out"; fail "ruff format --check: files are not formatted."; }
( cd "$S" && "$DEV/mypy" --strict --cache-dir "$T/.mypy" src ) >"$T/out" 2>&1 \
    || { show "$T/out"; fail "mypy --strict src reports errors."; }
( cd "$S" && PYTHONPATH="$S/src" "$DEV/python" -m pytest -q -p no:cacheprovider tests ) >"$T/out" 2>&1 \
    || { show "$T/out"; fail "pytest fails."; }

# ---------------------------------------------------------------- 2. packaging
info "2. wheel, locked install, entry point, version"
VERSION=$("$DEV/python" -c 'import sys,tomllib; print(tomllib.load(open(sys.argv[1],"rb"))["project"]["version"])' "$S/pyproject.toml" 2>/dev/null) \
    || fail "pyproject.toml has no [project] version."
[ -f "$S/requirements.lock" ] || fail "work/requirements.lock is missing."
"$DEV/python" - "$S/requirements.lock" >"$T/out" 2>&1 <<'PY' || { show "$T/out"; fail "requirements.lock must pin every dependency with ==."; }
import re, sys
text = open(sys.argv[1]).read().replace("\\\n", " ")
bad = [l for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")
       and not re.match(r"^\s*[A-Za-z0-9][A-Za-z0-9._-]*==[A-Za-z0-9.+!_-]+(\s+--hash=sha256:[0-9a-f]{64})*\s*(#.*)?$", l)]
if bad:
    print("lines that aren't 'name==version':", *bad[:5], sep="\n  ")
    sys.exit(1)
PY
"$DEV/python" -m pip wheel -q --no-deps --no-build-isolation -w "$T/dist" "$S" >"$T/out" 2>&1 \
    || { show "$T/out"; fail "building a wheel from work/ failed (pip wheel --no-deps --no-build-isolation)."; }
python3 -m venv "$T/lockvenv" || unrunnable "python3 -m venv failed."
L="$T/lockvenv/bin"
"$L/pip" install -q --no-deps -r "$S/requirements.lock" >"$T/out" 2>&1 \
    || { show "$T/out"; fail "pip install --no-deps -r requirements.lock failed in a fresh venv."; }
"$L/pip" install -q --no-deps "$T"/dist/*.whl >"$T/out" 2>&1 || { show "$T/out"; fail "installing the wheel failed."; }
"$L/pip" check >"$T/out" 2>&1 || { show "$T/out"; fail "pip check fails after installing requirements.lock and the wheel: the lock is missing (or has the wrong version of) a dependency."; }
[ -x "$L/podreaper" ] || fail "installing the package doesn't create a 'podreaper' command. Declare it under [project.scripts]."
got=$("$L/podreaper" --version 2>&1)
[ "$got" = "podreaper $VERSION" ] || fail "podreaper --version prints '$got', want 'podreaper $VERSION' (the version in pyproject.toml)."
"$L/python" -c 'import podreaper' 2>/dev/null || fail "the installed package can't be imported as 'podreaper'."
mkdir -p "$T/bump" && cp -R "$S/." "$T/bump/"
"$DEV/python" - "$T/bump/pyproject.toml" <<'PY' || unrunnable "could not bump the version."
import re, sys
p = sys.argv[1]; s = open(p).read()
s, n = re.subn(r'(?m)^(version\s*=\s*)"[^"]*"', r'\g<1>"9.9.9"', s, count=1)
assert n == 1
open(p, "w").write(s)
PY
"$DEV/python" -m pip wheel -q --no-deps --no-build-isolation -w "$T/dist2" "$T/bump" >"$T/out" 2>&1 \
    || { show "$T/out"; fail "building a wheel with the version bumped to 9.9.9 failed."; }
"$L/pip" install -q --no-deps --force-reinstall "$T"/dist2/*.whl >"$T/out" 2>&1 || { show "$T/out"; fail "installing the bumped wheel failed."; }
got=$("$L/podreaper" --version 2>&1)
[ "$got" = "podreaper 9.9.9" ] || fail "after changing only pyproject.toml's version to 9.9.9, podreaper --version prints '$got'. Keep the version in one place."

# ---------------------------------------------------------------- 3. the image
info "3. docker build and image checks"
MARK="m20-l06-decoy-$(date +%s%N)"
echo "API_TOKEN=$MARK" >"$S/.env"
mkdir -p "$S/.venv" && echo "$MARK" >"$S/.venv/decoy.txt"
docker build -q -t podreaper:dev "$S" >"$T/out" 2>&1 || { show "$T/out" 40; fail "docker build of work/ failed."; }
user=$(docker image inspect -f '{{.Config.User}}' podreaper:dev)
case "$user" in ""|root|0|0:*|root:*) fail "the image runs as root (USER is '${user:-unset}'). Add a non-root user and switch to it.";; esac
[[ "$user" =~ ^[0-9]+(:[0-9]+)?$ ]] || fail "the image's USER is '$user'. Use a numeric UID: Kubernetes can only enforce runAsNonRoot against a number."
size=$(docker image inspect -f '{{.Size}}' podreaper:dev)
[ "$size" -lt 600000000 ] || fail "the image is $((size / 1000000)) MB; want under 600 MB. Start from a slim base and leave build tools behind."
got=$(docker run --rm podreaper:dev --version 2>&1)
[ "$got" = "podreaper $VERSION" ] || fail "docker run podreaper:dev --version prints '$got', want 'podreaper $VERSION'. The image's entrypoint should be the podreaper command."
docker run --rm -i --entrypoint python podreaper:dev - "$MARK" "$("$DEV/python" -c 'import re,sys; print([l.split("==")[1].split()[0] for l in open(sys.argv[1]) if re.match(r"(?i)\s*kubernetes==", l)][0])' "$S/requirements.lock")" >"$T/out" 2>&1 <<'PY' || { show "$T/out"; fail "the image doesn't pass the checks above."; }
import importlib.metadata as md, os, shutil, sys
mark, kver = sys.argv[1], sys.argv[2]
problems = []
if os.getuid() == 0:
    problems.append("processes in the image run as root")
for cc in ("gcc", "cc", "make"):
    if shutil.which(cc):
        problems.append(f"the image contains a build tool ({cc}): build in one stage, ship from another")
try:
    if md.version("kubernetes") != kver:
        problems.append(f"the image has kubernetes {md.version('kubernetes')}, requirements.lock says {kver}: install from the lock")
except md.PackageNotFoundError:
    problems.append("the image's python can't find the kubernetes package")
for root, dirs, files in os.walk("/"):
    if root.startswith(("/proc", "/sys", "/dev")):
        dirs[:] = []
        continue
    for f in files:
        p = os.path.join(root, f)
        if f in (".env", "decoy.txt"):
            problems.append(f"{p}: files from the build context that must not ship (.env, .venv/) are in the image: add a .dockerignore")
        elif f.startswith("test_") and f.endswith(".py") and "site-packages" not in root:
            problems.append(f"{p}: the tests were copied into the image")
print("\n".join(sorted(set(problems))[:8]))
sys.exit(1 if problems else 0)
PY

# ---------------------------------------------------------------- 4. the cluster
info "4. k3d image import, the CronJob, RBAC, and a run"
k3d image import podreaper:dev -c "${DRILL_KUBE_CONTEXT#k3d-}" >"$T/out" 2>&1 || { show "$T/out"; unrunnable "k3d image import failed."; }
[ -d "$W/deploy" ] || fail "work/deploy/ is missing."
kc apply -f "$W/deploy/" >"$T/out" 2>&1 || { show "$T/out"; fail "kubectl apply -f work/deploy/ failed."; }
kc -n m20-l06 get cronjob podreaper -o json >"$T/cj.json" 2>"$T/out" || fail "there is no CronJob 'podreaper' in namespace m20-l06 after applying work/deploy/."
"$DEV/python" - "$T/cj.json" >"$T/out" 2>&1 <<'PY' || { show "$T/out"; fail "the CronJob isn't safe to run unattended yet."; }
import json, sys
cj = json.load(open(sys.argv[1]))["spec"]
job = cj["jobTemplate"]["spec"]
pod = job["template"]["spec"]
p = []
if cj.get("concurrencyPolicy") != "Forbid":
    p.append("concurrencyPolicy should be Forbid: two reapers must never run at once")
if not cj.get("startingDeadlineSeconds"):
    p.append("set startingDeadlineSeconds, so a run missed during an outage is skipped, not started late (or 100 at once)")
for k in ("successfulJobsHistoryLimit", "failedJobsHistoryLimit"):
    if k not in cj or cj[k] > 5:
        p.append(f"set {k} (at most 5)")
if job.get("backoffLimit", 6) > 2:
    p.append("jobTemplate backoffLimit should be 2 or less (the default 6 retries a broken run for minutes)")
if not job.get("activeDeadlineSeconds"):
    p.append("set jobTemplate activeDeadlineSeconds, so a hung run is killed")
if pod.get("serviceAccountName") != "podreaper":
    p.append("the pod should run as the ServiceAccount 'podreaper'")
psc = pod.get("securityContext") or {}
cs = pod.get("containers") or []
if len(cs) != 1:
    p.append("the pod should have exactly one container")
for c in cs:
    sc = c.get("securityContext") or {}
    if not (sc.get("runAsNonRoot") or psc.get("runAsNonRoot")):
        p.append("set runAsNonRoot: true (pod or container securityContext)")
    if sc.get("allowPrivilegeEscalation") is not False:
        p.append("set allowPrivilegeEscalation: false on the container")
    if sc.get("readOnlyRootFilesystem") is not True:
        p.append("set readOnlyRootFilesystem: true on the container")
    if "ALL" not in ((sc.get("capabilities") or {}).get("drop") or []):
        p.append("drop ALL capabilities on the container")
    r = c.get("resources") or {}
    for kind in ("requests", "limits"):
        if not all(k in (r.get(kind) or {}) for k in ("cpu", "memory")):
            p.append(f"set cpu and memory {kind} on the container")
    if c.get("image") != "podreaper:dev":
        p.append("the container image should be podreaper:dev (the image verify.sh built and imported)")
    if c.get("imagePullPolicy") not in ("IfNotPresent", "Never"):
        p.append("imagePullPolicy must let the node use the imported image (IfNotPresent or Never)")
print("\n".join(dict.fromkeys(p)))
sys.exit(1 if p else 0)
PY
SA=system:serviceaccount:m20-l06:podreaper
can() { [ "$(kc auth can-i --as="$SA" "$@" 2>/dev/null)" = yes ]; }
can list pods -n m20-l06 || fail "the ServiceAccount podreaper can't list pods in m20-l06."
can delete pods -n m20-l06 || fail "the ServiceAccount podreaper can't delete pods in m20-l06."
for args in "delete pods -n default" "list pods -n kube-system" "delete deployments -n m20-l06" "get secrets -n m20-l06" "create pods -n m20-l06" "update pods -n m20-l06"; do
    # shellcheck disable=SC2086
    can $args && fail "the ServiceAccount podreaper can '$args'. Grant only list and delete on pods, in m20-l06 only (a Role, not a ClusterRole)."
done

# test pods, all from the imported image
mkpod() {  # name phase-script [keep]
    local extra=""
    [ -n "${3:-}" ] && extra=', podreaper.example.com/keep: "true"'
    cat <<EOF | kc apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: $1
  namespace: m20-l06
  labels: {m20-verify: "true"$extra}
spec:
  restartPolicy: Never
  containers:
    - name: c
      image: podreaper:dev
      imagePullPolicy: Never
      command: ["python", "-c", "$2"]
EOF
}
kc -n m20-l06 delete pod -l m20-verify=true --wait=true >/dev/null 2>&1
mkpod done-ok "pass"
mkpod done-fail "raise SystemExit(1)"
mkpod done-keep "pass" keep
mkpod still-running "import time; time.sleep(900)"
phase() { kc -n m20-l06 get pod "$1" -o jsonpath='{.status.phase}' 2>/dev/null; }
phase_is() { [ "$(phase "$1")" = "$2" ]; }
for want in "done-ok Succeeded" "done-fail Failed" "done-keep Succeeded" "still-running Running"; do
    set -- $want
    wait_for 90 phase_is "$1" "$2" || unrunnable "test pod $1 did not reach $2 (it is '$(phase "$1")'). Does the image run 'python'?"
done
sleep 2
kc -n m20-l06 create job --from=cronjob/podreaper m20-verify-run --dry-run=client -o json >"$T/job.json" 2>"$T/out" \
    || { show "$T/out"; fail "kubectl create job --from=cronjob/podreaper failed."; }
"$DEV/python" - "$T/job.json" <<'PY' || unrunnable "could not prepare the verify Job."
import json, sys
p = sys.argv[1]; job = json.load(open(p))
job["metadata"].setdefault("labels", {})["m20-verify"] = "true"
c = job["spec"]["template"]["spec"]["containers"][0]
c["env"] = [e for e in c.get("env", []) if e.get("name") not in ("PODREAPER_MIN_AGE_SECONDS", "PODREAPER_NAMESPACE")]
c["env"].append({"name": "PODREAPER_MIN_AGE_SECONDS", "value": "0"})
json.dump(job, open(p, "w"))
PY
kc -n m20-l06 delete job m20-verify-run --ignore-not-found --wait=true >/dev/null 2>&1
kc apply -f "$T/job.json" >"$T/out" 2>&1 || { show "$T/out"; fail "creating a Job from the CronJob failed."; }
done_job() { local s; s=$(kc -n m20-l06 get job m20-verify-run -o jsonpath='{.status.succeeded}{"/"}{.status.failed}' 2>/dev/null); [ "${s%/*}" = 1 ] || [ -n "${s#*/}" ]; }
if ! wait_for 120 done_job; then
    kc -n m20-l06 describe job m20-verify-run 2>&1 | tail -n 15 >"$T/out"; show "$T/out"
    fail "the Job from the CronJob didn't finish within 2 minutes."
fi
if [ "$(kc -n m20-l06 get job m20-verify-run -o jsonpath='{.status.succeeded}')" != 1 ]; then
    kc -n m20-l06 logs -l job-name=m20-verify-run --tail=20 >"$T/out" 2>&1
    kc -n m20-l06 get pods -l job-name=m20-verify-run -o wide >>"$T/out" 2>&1
    show "$T/out" 30
    fail "the Job from the CronJob failed. Its logs are above."
fi
exists() { kc -n m20-l06 get pod "$1" >/dev/null 2>&1; }
gone() { ! exists "$1"; }
wait_for 20 gone done-ok || fail "the run didn't delete the Succeeded pod done-ok."
gone done-fail || fail "the run didn't delete the Failed pod done-fail."
exists done-keep || fail "the run deleted done-keep, which is labelled podreaper.example.com/keep=true."
exists still-running || fail "the run deleted a Running pod."

pass "podreaper is linted, typed, tested, locked, packaged with one version, shipped as a slim non-root image, and runs as a least-privilege CronJob."
