#!/usr/bin/env bash
# Grades work/featctl.py black-box. A checker (written below) runs `python3 featctl.py` with
# a controlled environment on temporary flag files: every command in table and JSON form,
# global options before and after the subcommand, the environment variables, idempotent and
# dry-run `set` (watching whether the file is touched), usage and data errors, a broken pipe,
# and `ramp` run to completion and interrupted with SIGINT and SIGTERM.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
m20_require_python

W="$DRILL_DIR/work"
[ -f "$W/featctl.py" ] || fail "work/featctl.py not found. Run ./setup.sh first."

T=$(mktemp -d)
cleanup() { pkill -KILL -f "$T/featctl.py" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
cp "$W/featctl.py" "$T/featctl.py"

cat > "$T/check.py" <<'PY'
import json, os, signal, subprocess, sys, time
from pathlib import Path

T = Path(sys.argv[1]); TOOL = str(T / "featctl.py")
FLAGS = [
    {"name": "new-checkout", "enabled": True, "rollout": 25, "owner": "payments", "ticket": "PAY-88"},
    {"name": "dark-mode", "enabled": False, "rollout": 0, "owner": "web"},
    {"name": "search-v2", "enabled": True, "rollout": 100, "owner": "search"},
    {"name": "bulk-export", "enabled": True, "rollout": 5, "owner": "payments"},
]
BY = {f["name"]: f for f in FLAGS}

def die(msg):
    print(msg, file=sys.stderr); sys.exit(1)

def view(f):
    return {k: f[k] for k in ("name", "enabled", "rollout", "owner")}

def write(path, flags):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"flags": flags, "version": 7}, indent=2))

def reset_sigint():
    signal.signal(signal.SIGINT, signal.SIG_DFL)

def env(extra=None):
    e = {"PATH": os.environ["PATH"], "HOME": str(T / "home"), "LANG": "C.UTF-8"}
    e.update(extra or {})
    return e

def run(*args, extra=None, cwd=None):
    try:
        p = subprocess.run([sys.executable, TOOL, *args], capture_output=True, text=True, timeout=20,
                           env=env(extra), cwd=cwd or T, preexec_fn=reset_sigint)
    except subprocess.TimeoutExpired:
        die(f"featctl {' '.join(args)} did not finish within 20s.")
    return p

def show(args):
    return "featctl " + " ".join(args)

def ok(args, p):
    if p.returncode != 0:
        die(f"{show(args)}: exit {p.returncode}, want 0. stderr:\n{p.stderr[-1200:]}")

def table(args, p, names):
    ok(args, p)
    lines = p.stdout.rstrip("\n").split("\n")
    if lines[0].split() != ["NAME", "ENABLED", "ROLLOUT", "OWNER"]:
        die(f"{show(args)}: want a table whose first line is the header NAME ENABLED ROLLOUT OWNER, got:\n{p.stdout}")
    rows = [l.split() for l in lines[1:]]
    want = [[n, str(BY[n]["enabled"]).lower(), str(BY[n]["rollout"]), BY[n]["owner"]] for n in names]
    if rows != want:
        die(f"{show(args)}: rows should be {want} (sorted by name), got:\n{p.stdout}")

def flags_json(args, p, names):
    ok(args, p)
    try:
        got = json.loads(p.stdout)
    except ValueError:
        die(f"{show(args)}: stdout is not one JSON document:\n{p.stdout[:800]}")
    want = {"flags": [view(BY[n]) for n in names]}
    if got != want:
        die(f"{show(args)}: want {json.dumps(want)}\n  got {p.stdout.strip()[:800]}")

def err(args, p, code):
    if p.returncode != code:
        die(f"{show(args)}: exit {p.returncode}, want {code}. stderr:\n{p.stderr[-800:]}")
    if p.stdout.strip():
        die(f"{show(args)}: stdout must be empty when the command fails, got:\n{p.stdout[:500]}")
    if not p.stderr.strip():
        die(f"{show(args)}: say what went wrong on stderr.")

def snap(path):
    st = path.stat()
    return (path.read_bytes(), st.st_ino, st.st_mtime_ns)

def only_file(desc, path):
    names = sorted(x.name for x in path.parent.iterdir())
    if names != [path.name]:
        die(f"{desc}: the flags file's directory should hold only the flags file, found {names} (temp files left behind?)")

def data(path):
    try:
        return json.loads(path.read_text())
    except ValueError as e:
        die(f"the flags file is no longer valid JSON: {e}")

f = T / "a" / "flags.json"
write(f, FLAGS)
ALL = ["bulk-export", "dark-mode", "new-checkout", "search-v2"]

# 1. list and get, options before and after the subcommand
for a in (["list", "--file", str(f)], ["--file", str(f), "list"], [f"--file={f}", "list"]):
    table(a, run(*a), ALL)
for a in (["list", "-o", "json", "--file", str(f)], ["-o", "json", "--file", str(f), "list"],
          ["--output=json", "list", "--file", str(f)], ["--file", str(f), "-o", "json", "list"]):
    flags_json(a, run(*a), ALL)
a = ["list", "--owner", "payments", "-o", "json", "--file", str(f)]; flags_json(a, run(*a), ["bulk-export", "new-checkout"])
a = ["list", "--owner", "nobody", "--file", str(f)]; table(a, run(*a), [])
a = ["get", "new-checkout", "--file", str(f)]; table(a, run(*a), ["new-checkout"])
a = ["-o", "json", "get", "dark-mode", "--file", str(f)]; p = run(*a); ok(a, p)
if json.loads(p.stdout or "null") != view(BY["dark-mode"]):
    die(f"{show(a)}: want {json.dumps(view(BY['dark-mode']))}, got {p.stdout.strip()}")

# 2. where settings come from
f2 = T / "b" / "flags.json"; write(f2, [BY["search-v2"]])
a = ["list"]
table(a + ["(FEATCTL_FILE set)"], run(*a, extra={"FEATCTL_FILE": str(f2)}), ["search-v2"])
table(a + ["--file F (beats FEATCTL_FILE)"], run("list", "--file", str(f), extra={"FEATCTL_FILE": str(f2)}), ALL)
flags_json(a + ["(FEATCTL_OUTPUT=json)"], run("list", "--file", str(f), extra={"FEATCTL_OUTPUT": "json"}), ALL)
table(a + ["-o table (beats FEATCTL_OUTPUT=json)"], run("list", "-o", "table", "--file", str(f), extra={"FEATCTL_OUTPUT": "json"}), ALL)
table(a + ["(FEATCTL_OUTPUT empty)"], run("list", "--file", str(f), extra={"FEATCTL_OUTPUT": ""}), ALL)
table(a + ["(flags.json in the current directory)"], run("list", cwd=f2.parent), ["search-v2"])
err(["list", "(FEATCTL_OUTPUT=yaml)"], run("list", "--file", str(f), extra={"FEATCTL_OUTPUT": "yaml"}), 2)

# 3. set: dry run, real change, idempotent re-run
before = snap(f)
a = ["set", "dark-mode", "--enabled", "--rollout", "10", "--dry-run", "--file", str(f)]
p = run(*a); ok(a, p)
if p.stdout.strip() != "flag/dark-mode updated (dry run)":
    die(f"{show(a)}: stdout {p.stdout.strip()!r}, want 'flag/dark-mode updated (dry run)'")
a = ["-o", "json", "set", "dark-mode", "--enabled", "--rollout", "10", "--dry-run", "--file", str(f)]
p = run(*a); ok(a, p)
want = {"flag": {"name": "dark-mode", "enabled": True, "rollout": 10, "owner": "web"}, "changed": True, "dry_run": True}
if json.loads(p.stdout or "null") != want:
    die(f"{show(a)}: want {json.dumps(want)}, got {p.stdout.strip()}")
if snap(f) != before:
    die("set --dry-run touched the flags file.")
a = ["--file", str(f), "set", "dark-mode", "--rollout", "10", "--enabled"]
p = run(*a); ok(a, p)
if p.stdout.strip() != "flag/dark-mode updated":
    die(f"{show(a)}: stdout {p.stdout.strip()!r}, want 'flag/dark-mode updated'")
d = data(f)
fl = {x["name"]: x for x in d.get("flags", [])}
if fl.get("dark-mode", {}).get("enabled") is not True or fl["dark-mode"].get("rollout") != 10:
    die(f"after {show(a)} the file has dark-mode = {fl.get('dark-mode')}; want enabled true, rollout 10.")
if fl.get("new-checkout") != BY["new-checkout"] or fl.get("search-v2") != BY["search-v2"] or d.get("version") != 7 or len(fl) != 4:
    die("set changed or dropped other parts of the file (other flags, extra keys like 'ticket', or top-level keys). Keep everything else as it was.")
if f.stat().st_ino == before[1]:
    die("set rewrote the flags file in place (same inode). Write a temp file next to it and os.replace() it over the old one.")
only_file("after set", f)
before = snap(f)
time.sleep(0.05)
p = run(*a); ok(a, p)
if p.stdout.strip() != "flag/dark-mode unchanged":
    die(f"running the same set again: stdout {p.stdout.strip()!r}, want 'flag/dark-mode unchanged'")
if snap(f) != before:
    die("set with nothing to change touched the flags file (contents, inode or mtime changed). An idempotent set writes nothing.")
a = ["set", "dark-mode", "--enabled", "--dry-run", "--file", str(f)]
p = run(*a); ok(a, p)
if p.stdout.strip() != "flag/dark-mode unchanged (dry run)":
    die(f"{show(a)}: stdout {p.stdout.strip()!r}, want 'flag/dark-mode unchanged (dry run)'")
a = ["set", "search-v2", "--rollout", "100", "-o", "json", "--file", str(f)]
p = run(*a); ok(a, p)
want = {"flag": view(BY["search-v2"]), "changed": False, "dry_run": False}
if json.loads(p.stdout or "null") != want:
    die(f"{show(a)}: want {json.dumps(want)}, got {p.stdout.strip()}")
a = ["set", "new-checkout", "--disabled", "-o", "json", "--file", str(f)]
p = run(*a); ok(a, p)
want = {"flag": {"name": "new-checkout", "enabled": False, "rollout": 25, "owner": "payments"}, "changed": True, "dry_run": False}
if json.loads(p.stdout or "null") != want:
    die(f"{show(a)}: want {json.dumps(want)}, got {p.stdout.strip()}")
nc = {x["name"]: x for x in data(f)["flags"]}["new-checkout"]
if nc.get("enabled") is not False or nc.get("ticket") != "PAY-88":
    die(f"after set new-checkout --disabled the file has {nc}; want enabled false and the 'ticket' key kept.")

# 4. errors
write(f, FLAGS)
before = f.read_bytes()
F = ["--file", str(f)]
for args in ([], ["frobnicate"], ["get"], ["get", "a", "b"], ["list", "--bogus"], ["list", "-o", "yaml"],
             ["set", "dark-mode"], ["set", "dark-mode", "--enabled", "--disabled"],
             ["set", "dark-mode", "--rollout", "101"], ["set", "dark-mode", "--rollout", "-1"],
             ["set", "dark-mode", "--rollout", "many"], ["set", "dark-mode", "--enabled", "true"],
             ["ramp", "dark-mode"], ["ramp", "dark-mode", "--to", "150"],
             ["ramp", "dark-mode", "--to", "50", "--step", "0"],
             ["ramp", "dark-mode", "--to", "50", "--interval", "soon"],
             ["ramp", "dark-mode", "--to", "50", "--interval", "-1"]):
    err(args + F, run(*(args + F)), 2)
for args in (["get", "nope"], ["set", "nope", "--enabled"], ["ramp", "nope", "--to", "5"]):
    err(args + F, run(*(args + F)), 1)
bad = T / "bad"; bad.mkdir()
(bad / "broken.json").write_text('{"flags": [')
(bad / "wrong.json").write_text('{"items": []}')
for name in ("missing.json", "broken.json", "wrong.json"):
    a = ["list", "--file", str(bad / name)]
    err(a, run(*a), 3)
err(["list", "(no flags.json in the current directory)"], run("list", cwd=bad), 3)
if f.read_bytes() != before:
    die("a failed command changed the flags file.")

# 5. a reader that goes away early
big = T / "big" / "flags.json"
write(big, [{"name": f"flag-{i:05d}", "enabled": True, "rollout": i % 101, "owner": "load"} for i in range(5000)])
proc = subprocess.Popen([sys.executable, TOOL, "list", "--file", str(big)], stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, env=env(), preexec_fn=reset_sigint)
proc.stdout.readline(); proc.stdout.close()
try:
    _, e = proc.communicate(timeout=20)
except subprocess.TimeoutExpired:
    proc.kill(); die("featctl list | head -n 1: featctl did not exit after its reader went away.")
if b"Traceback" in e or b"BrokenPipeError" in e:
    die("featctl list | head -n 1 prints a BrokenPipeError traceback on stderr:\n" + e.decode()[-600:])

# 6. ramp
def ramp(name, to, step, interval, sig=None, delay=0.0):
    a = [sys.executable, TOOL, "ramp", name, "--to", str(to), "--step", str(step), "--interval", str(interval), "--file", str(f)]
    proc = subprocess.Popen(a, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env(), preexec_fn=reset_sigint)
    took = 0.0
    if sig is not None:
        try:
            proc.wait(timeout=delay)
            die(f"ramp exited (code {proc.returncode}) before it was signalled. stderr:\n{proc.stderr.read()[-600:]}")
        except subprocess.TimeoutExpired:
            pass
        sent = time.monotonic(); proc.send_signal(sig)
    try:
        out, e = proc.communicate(timeout=15)
    except subprocess.TimeoutExpired:
        proc.kill(); die(f"ramp {name} did not exit within 15s (signal: {sig}).")
    if sig is not None:
        took = time.monotonic() - sent
    lines = [l.strip() for l in out.splitlines() if l.strip()]
    if proc.returncode < 0:
        die(f"ramp was killed by signal {-proc.returncode} instead of handling it (no exit code). Catch SIGINT and SIGTERM and exit 130/143.")
    return lines, proc.returncode, took, e

def rollout(name):
    return {x["name"]: x for x in data(f)["flags"]}[name].get("rollout")

write(f, FLAGS)
lines, code, _, e = ramp("bulk-export", 30, 10, 0.05)
if code != 0 or lines != ["flag/bulk-export rollout=15", "flag/bulk-export rollout=25", "flag/bulk-export rollout=30"]:
    die(f"ramp bulk-export --to 30 --step 10 (from 5): exit {code}, stdout {lines}; want exit 0 and rollout=15, 25, 30. stderr:\n{e[-600:]}")
lines, code, _, e = ramp("search-v2", 85, 10, 0.05)
if code != 0 or lines != ["flag/search-v2 rollout=90", "flag/search-v2 rollout=85"]:
    die(f"ramp search-v2 --to 85 --step 10 (from 100): exit {code}, stdout {lines}; want exit 0 and rollout=90, 85.")
if rollout("bulk-export") != 30 or rollout("search-v2") != 85:
    die("after the ramps the file should have bulk-export at 30 and search-v2 at 85.")
only_file("after ramp", f)
t0 = time.monotonic()
lines, code, _, _ = ramp("search-v2", 85, 10, 5)
if code != 0 or lines or time.monotonic() - t0 > 3:
    die(f"ramp of a flag already at its target: exit {code}, stdout {lines}; want exit 0 at once with no output.")

write(f, FLAGS)
lines, code, took, e = ramp("dark-mode", 100, 10, 2, signal.SIGINT, 2.6)
if code != 130:
    die(f"ramp interrupted by SIGINT: exit {code}, want 130. stderr:\n{e[-600:]}")
if took > 0.7:
    die(f"ramp --interval 2 took {took:.2f}s to exit after SIGINT; cut the wait short.")
if rollout("dark-mode") != 10 or lines != ["flag/dark-mode rollout=10"]:
    die(f"ramp --interval 2, SIGINT after 2.6s: the file has rollout {rollout('dark-mode')} and stdout was {lines}; want exactly one completed step (10).")
only_file("after SIGINT", f)
write(f, FLAGS)
lines, code, took, e = ramp("dark-mode", 100, 10, 2, signal.SIGTERM, 0.8)
if code != 143:
    die(f"ramp interrupted by SIGTERM: exit {code}, want 143. stderr:\n{e[-600:]}")
if took > 0.7:
    die(f"ramp took {took:.2f}s to exit after SIGTERM.")
if rollout("dark-mode") != 0 or lines:
    die(f"ramp --interval 2, SIGTERM after 0.8s: rollout is {rollout('dark-mode')} and stdout was {lines}; want 0 and nothing (no step completed).")
only_file("after SIGTERM", f)
print("ok")
PY

info "running featctl black-box (about 10 seconds)"
python3 "$T/check.py" "$T" 2>"$T/.err" >/dev/null; rc=$?
if [ $rc -ne 0 ]; then
    sed 's/^/    /' "$T/.err" | head -n 30 >&2
    fail "featctl does not meet the contract."
fi
pass "featctl takes options anywhere, keeps stdout for data, is idempotent, writes atomically, survives a broken pipe and stops promptly on SIGINT and SIGTERM."
