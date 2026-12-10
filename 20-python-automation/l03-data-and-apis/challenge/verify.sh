#!/usr/bin/env bash
# Grades work/invreport.py black-box against the fake inventory API that setup.sh started.
# For each scenario the checker (written below) switches the fake API's fault injection,
# runs your tool with the challenge's .venv python, and then reads the API's request log:
# which pages were asked for, how often, how far apart, and with what credentials.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
m20_venv_require "$DRILL_DIR/requirements.txt"

W="$DRILL_DIR/work"; RUN="$DRILL_DIR/.run"
[ -f "$W/invreport.py" ] || fail "work/invreport.py not found. Run ./setup.sh first."
[ -s "$RUN/token" ] && [ -s "$RUN/port" ] || unrunnable "the fake API isn't set up. Run ./setup.sh."
PORT=$(cat "$RUN/port")
check_port 127.0.0.1 "$PORT" || unrunnable "the fake API isn't running on 127.0.0.1:$PORT. Run ./setup.sh (it restarts it)."

T=$(mktemp -d)
cleanup() {
    pkill -KILL -f "$T/invreport.py" 2>/dev/null
    python3 -c "import urllib.request; urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:$PORT/_admin/scenario/default', method='POST'), timeout=5)" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
cp "$W/invreport.py" "$T/invreport.py"

cat > "$T/check.py" <<'PY'
import json, os, subprocess, sys, time, urllib.request
from pathlib import Path

T, PY, CHAL, PORT = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]), sys.argv[4]
API = f"http://127.0.0.1:{PORT}"
TOKEN = (CHAL / ".run" / "token").read_text().strip()
sys.path.insert(0, str(CHAL))
import fakeapi  # the same generator the fake API serves from

def die(msg):
    print(msg, file=sys.stderr); sys.exit(1)

def admin(method, path):
    req = urllib.request.Request(API + path, method=method)
    with urllib.request.urlopen(req, timeout=5) as r:
        return json.load(r)

POLICY = "required_labels:\n  - owner\n  - env\nallowed_zones: [us-central1-a, us-central1-b, us-central1-c, europe-west1-b]\n"

def expected(required=("owner", "env"), zones=("us-central1-a", "us-central1-b", "us-central1-c", "europe-west1-b")):
    v = []
    for it in fakeapi.ITEMS:
        p = [f"missing label: {l}" for l in required if l not in it["labels"]]
        if zones is not None and it["zone"] not in zones:
            p.append(f"zone not allowed: {it['zone']}")
        if p:
            v.append({"id": it["id"], "name": it["name"], "problems": p})
    return {"total": len(fakeapi.ITEMS), "violations": sorted(v, key=lambda x: x["id"])}

n = 0
def run(scenario, policy=POLICY, token=TOKEN, extra=(), pre=None, limit=40):
    global n
    n += 1
    d = T / f"run{n}"; (d / "out").mkdir(parents=True)
    pol = d / "policy.yaml"; pol.write_text(policy)
    out = d / "out" / "report.json"
    if pre is not None:
        out.write_text(pre)
    admin("POST", f"/_admin/scenario/{scenario}")
    env = {"PATH": os.environ["PATH"], "HOME": str(d), "LANG": "C.UTF-8"}
    if token is not None:
        env["INVENTORY_TOKEN"] = token
    t0 = time.monotonic()
    try:
        p = subprocess.run([PY, str(T / "invreport.py"), "--api", API, "--policy", str(pol), "--out", str(out), *extra],
                           capture_output=True, text=True, env=env, cwd=d, timeout=limit)
    except subprocess.TimeoutExpired:
        die(f"[{scenario}] invreport.py was still running after {limit}s. Does every request have a timeout, and is the number of retries capped?")
    took = time.monotonic() - t0
    log = admin("GET", "/_admin/log")["requests"]
    if TOKEN in p.stdout or TOKEN in p.stderr:
        die(f"[{scenario}] the API token appears in the tool's output or logs.")
    return p, log, out, took

def by_page(log):
    pages = {}
    for r in log:
        pages.setdefault(r["page"], []).append(r)
    return pages

def report(tag, out, want):
    try:
        got = json.loads(out.read_text())
    except FileNotFoundError:
        die(f"[{tag}] no report was written to --out.")
    except ValueError as e:
        die(f"[{tag}] the report is not valid JSON: {e}")
    if got != want:
        if isinstance(got, dict) and got.get("total") != want["total"]:
            die(f"[{tag}] report total is {got.get('total')}, want {want['total']}. Are you following next_page_token to the end?")
        die(f"[{tag}] the report's violations are wrong. First expected entries:\n  {json.dumps(want['violations'][:3])}\n  got: {json.dumps(got)[:600]}")

def only(tag, out, names):
    got = sorted(x.name for x in out.parent.iterdir())
    if got != sorted(names):
        die(f"[{tag}] the --out directory holds {got}, want {sorted(names)} (temp files left, or a report written after a failure?)")

def gaps(reqs):
    return [round(b["t"] - a["t"], 3) for a, b in zip(reqs, reqs[1:])]

# 1. a bad day: 503, 429 with Retry-After: 2, 502; a page shorter than page_size mid-list
p, log, out, took = run("flaky")
if p.returncode != 0:
    die(f"[flaky] exit {p.returncode}, want 0 (every fault in this scenario is transient). stderr:\n{p.stderr[-1500:]}")
if not all(r["auth_ok"] for r in log):
    die("[flaky] a request was sent without the right 'Authorization: Bearer <token>' header.")
report("flaky", out, expected())
only("flaky", out, ["report.json"])
pages = by_page(log)
if sorted(pages) != [0, 1, 2, 3, 4]:
    die(f"[flaky] pages requested: {sorted(k for k in pages if k is not None)}, want 0-4.")
if any(r["query"].get("page_size") != "10" for r in log):
    die("[flaky] every request should send page_size=10 (the default --page-size).")
for idx, want_n in ((0, 1), (1, 2), (2, 2), (3, 1), (4, 2)):
    if len(pages[idx]) != want_n:
        die(f"[flaky] page {idx} was requested {len(pages[idx])} time(s), want {want_n}. Retry 429/5xx once they've cleared; don't re-request pages that succeeded.")
g = gaps(pages[1])[0]
if g < 0.24:
    die(f"[flaky] after a 503 the retry came {g:.2f}s later; wait at least 0.25s before the first retry.")
g = gaps(pages[2])[0]
if g < 1.95:
    die(f"[flaky] after a 429 with 'Retry-After: 2' the retry came {g:.2f}s later. Honour Retry-After.")

# 2. --page-size, and a clean run
p, log, out, _ = run("clean", extra=["--page-size", "7"])
if p.returncode != 0:
    die(f"[clean, --page-size 7] exit {p.returncode}. stderr:\n{p.stderr[-1200:]}")
report("clean, --page-size 7", out, expected())
if {r["query"].get("page_size") for r in log} != {"7"}:
    die("[clean] --page-size 7 should send page_size=7 on every request.")
if len(log) != len({r["page"] for r in log}):
    die("[clean] with no faults, every page should be requested exactly once.")

# 3. a request that hangs
p, log, out, took = run("slow", limit=25)
if p.returncode != 0:
    die(f"[slow] exit {p.returncode}, want 0: the first request hangs, its retry answers at once. stderr:\n{p.stderr[-1200:]}")
report("slow", out, expected())
if took > 8:
    die(f"[slow] the run took {took:.1f}s; the hanging request should time out after 2s and be retried.")
first = by_page(log)[0]
if len(first) != 2 or first[1]["t"] - first[0]["t"] > 3.5:
    die(f"[slow] page 0 should be requested twice, the retry about 2s after the hung request; got {len(first)} request(s) at {[r['t'] for r in first]}.")

# 4. a page that never recovers
p, log, out, took = run("down", pre='{"old": true}')
if p.returncode != 1:
    die(f"[down] page 1 always answers 503: exit {p.returncode}, want 1. stderr:\n{p.stderr[-1200:]}")
if out.read_text() != '{"old": true}':
    die("[down] the fetch failed, but the existing report was changed. Write the report only when every page was fetched.")
only("down", out, ["report.json"])
reqs = by_page(log).get(1, [])
if len(reqs) != 5:
    die(f"[down] page 1 was requested {len(reqs)} times; make at most 5 attempts per request, then give up.")
for i, (g, mn) in enumerate(zip(gaps(reqs), (0.25, 0.5, 1.0, 2.0))):
    if g < mn - 0.02:
        die(f"[down] wait before retry {i + 1} was {g:.2f}s; want at least {mn}s (0.25s, doubling each time). Waits: {gaps(reqs)}")

# 5. a client error is not retried
p, log, out, _ = run("client-error")
if p.returncode != 1:
    die(f"[client-error] page 1 answers 400: exit {p.returncode}, want 1.")
if len(by_page(log).get(1, [])) != 1:
    die(f"[client-error] a 400 was retried ({len(by_page(log).get(1, []))} requests). Client errors don't get better by retrying.")
if out.exists():
    die("[client-error] a report was written although the fetch failed.")

# 6. a wrong token: 401, not retried; no token: exit 2, no request
p, log, out, _ = run("clean", token="tok_wrong")
if p.returncode != 1 or len(log) != 1:
    die(f"[wrong token] exit {p.returncode} after {len(log)} request(s); want exit 1 after exactly one (401 is not retryable).")
if "401" not in p.stderr:
    die("[wrong token] say on stderr that the API answered 401.")
p, log, out, _ = run("clean", token=None)
if p.returncode != 2 or log:
    die(f"[no INVENTORY_TOKEN] exit {p.returncode} after {len(log)} request(s); want exit 2 and no request.")
p, log, out, _ = run("clean", token="")
if p.returncode != 2 or log:
    die(f"[empty INVENTORY_TOKEN] exit {p.returncode} after {len(log)} request(s); want exit 2 and no request.")

# 7. policies
p, log, out, _ = run("clean", policy="required_labels: [cost-center]\n")
if p.returncode != 0:
    die(f"[policy with only required_labels] exit {p.returncode}. stderr:\n{p.stderr[-800:]}")
report("policy with only required_labels: [cost-center]", out, expected(required=("cost-center",), zones=None))
p, log, out, _ = run("clean", policy="{}\n")
if p.returncode != 0:
    die(f"[an empty policy mapping] exit {p.returncode}, want 0.")
report("empty policy", out, {"total": 47, "violations": []})
pwned = T / "PWNED"
bad = {
    "a policy with a python/object tag": f"required_labels: !!python/object/apply:os.system ['touch {pwned}']\n",
    "a policy that isn't valid YAML": "required_labels: [owner\n",
    "a policy that is a list": "- owner\n- env\n",
    "required_labels as a string": "required_labels: owner\n",
    "allowed_zones with a number in it": "allowed_zones: [us-central1-a, 42]\n",
    "a policy with an unknown key": "required_labels: [owner]\nmax_age_days: 30\n",
}
for desc, text in bad.items():
    p, log, out, _ = run("clean", policy=text)
    if pwned.exists():
        die("loading the policy executed a command (a !!python/object/apply tag). Load YAML with a safe loader.")
    if p.returncode != 3:
        die(f"[{desc}] exit {p.returncode}, want 3. stderr:\n{p.stderr[-600:]}")
    if log:
        die(f"[{desc}] the tool called the API before validating the policy.")
    if out.exists():
        die(f"[{desc}] a report was written although the policy is invalid.")
    if not p.stderr.strip():
        die(f"[{desc}] say what's wrong with the policy on stderr.")
print("ok")
PY

info "running invreport.py against the fake API (about 15 seconds)"
"$M20_PY" "$T/check.py" "$T" "$M20_PY" "$DRILL_DIR" "$PORT" 2>"$T/.err" >/dev/null; rc=$?
if [ $rc -ne 0 ]; then
    sed 's/^/    /' "$T/.err" | head -n 30 >&2
    fail "invreport.py does not meet the contract."
fi
pass "invreport.py pages to the end, times out, retries only what's retryable with backoff and Retry-After, keeps the token out of the logs and loads YAML safely."
