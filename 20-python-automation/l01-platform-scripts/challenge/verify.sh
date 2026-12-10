#!/usr/bin/env bash
# Grades work/dbbackup.py black-box. A checker (written below) runs the script against a
# fake dump command on temporary directories:
#   - a normal run with awkward database names, from a different working directory
#   - a run where one dump fails and one hangs past the timeout, over existing good dumps
#   - log levels, and every kind of configuration error
# Nothing outside a temporary directory is touched, and any fake dump process still running
# at the end is killed.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
m20_require_python

W="$DRILL_DIR/work"
[ -f "$W/dbbackup.py" ] || fail "work/dbbackup.py not found. Run ./setup.sh first."

T=$(mktemp -d)
cleanup() {
    # stop any fake dump process the script under test left running
    pkill -KILL -f "$T/bin/dumpdb" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT

mkdir -p "$T/bin"
cat > "$T/bin/dumpdb" <<'FAKE'
#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write(json.dumps({"argv": args, "pw": os.environ.get("DUMPDB_PASSWORD"), "pid": os.getpid()}) + "\n")
if len(args) != 2 or args[0] != "--format=custom":
    print(f"dumpdb: usage: dumpdb --format=custom NAME (got {args!r})", file=sys.stderr)
    sys.exit(64)
name = args[1]
fail = json.loads(os.environ.get("FAKE_FAIL", "[]"))
slow = json.loads(os.environ.get("FAKE_SLOW", "[]"))
body = ("PGDMP:" + name + ":" + "x" * 199_990 + "\n").encode()
if name in fail or name in slow:
    sys.stdout.buffer.write(body[:70_000])
    sys.stdout.flush()
    if name in slow:
        time.sleep(40)
    print("dumpdb: " + name + ": connection to server lost", file=sys.stderr)
    sys.exit(1)
sys.stdout.buffer.write(body)
FAKE
chmod +x "$T/bin/dumpdb"

cat > "$T/check.py" <<'PY'
import json, os, shutil, signal, subprocess, sys, time
from pathlib import Path

T = Path(sys.argv[1]); SCRIPT = sys.argv[2]
PW = "hunter2-very-secret"
n = 0

def die(msg):
    print(msg, file=sys.stderr)
    sys.exit(1)

def body(name):
    return ("PGDMP:" + name + ":" + "x" * 199_990 + "\n").encode()

def case(databases, extra="", out='"out"', files=None):
    global n
    n += 1
    d = T / f"case{n}"
    cfg = d / "cfg"; run = d / "run"
    cfg.mkdir(parents=True); run.mkdir()
    toml = f"output_dir = {out}\ntimeout_seconds = 2\n" + extra
    if databases is not None:
        toml += "databases = [" + ", ".join(json.dumps(x) for x in databases) + "]\n"
    (cfg / "dbbackup.toml").write_text(toml)
    for rel, data in (files or {}).items():
        p = cfg / rel; p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(data)
    return d, cfg, run

def run(d, cwd, env=None, config=True, fail=(), slow=()):
    log = d / "fake.log"; log.touch()
    e = {"PATH": f"{T/'bin'}:{os.environ['PATH']}", "HOME": str(d), "LANG": "C.UTF-8",
         "FAKE_LOG": str(log), "FAKE_FAIL": json.dumps(list(fail)), "FAKE_SLOW": json.dumps(list(slow)),
         "DBBACKUP_PASSWORD": PW}
    if config:
        e["DBBACKUP_CONFIG"] = str(d / "cfg" / "dbbackup.toml")
    e.update(env or {})
    e = {k: v for k, v in e.items() if v is not None}
    t0 = time.monotonic()
    try:
        p = subprocess.run([sys.executable, SCRIPT], cwd=cwd, env=e, capture_output=True, timeout=45)
    except subprocess.TimeoutExpired:
        die("dbbackup.py was still running after 45 seconds. A hung dump must be stopped by timeout_seconds.")
    took = time.monotonic() - t0
    calls = [json.loads(l) for l in log.read_text().splitlines() if l.strip()]
    return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace"), took, calls

def summary(desc, out, ok, failed):
    try:
        got = json.loads(out)
    except ValueError:
        die(f"{desc}: stdout must be exactly one JSON object (logs go to stderr). Got:\n{out[:800]}")
    if got != {"ok": ok, "failed": failed}:
        die(f'{desc}: stdout summary is {json.dumps(got)}, want {json.dumps({"ok": ok, "failed": failed})}')

def alive(pid):
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().split(") ")[-1][0] != "Z"
    except FileNotFoundError:
        return False

def files_in(p):
    return sorted(x.name for x in p.iterdir()) if p.exists() else []

# 1. the normal run, awkward names, run from another directory, relative output_dir
names = ["orders", "customer accounts", "x; touch PWNED", "o'brien", "$(id)"]
d, cfg, rundir = case(names)
code, out, err, _, calls = run(d, rundir)
if code != 0:
    die(f"a normal run of 5 databases exited {code}, want 0. stderr:\n{err[-1500:]}")
summary("normal run", out, names, [])
for root in (d, cfg, rundir, cfg / "out"):
    if (root / "PWNED").exists():
        die("a database named 'x; touch PWNED' ran 'touch PWNED': the name went through a shell.")
if (rundir / "out").exists():
    die("output_dir \"out\" was created in the current directory; relative paths are relative to the config file's directory.")
want = sorted(n + ".dump" for n in names)
if files_in(cfg / "out") != want:
    die(f"output_dir should hold exactly {want}, found {files_in(cfg / 'out')} (temporary files left behind? names mangled?)")
for name in names:
    if (cfg / "out" / (name + ".dump")).read_bytes() != body(name):
        die(f"{name}.dump does not hold exactly what the dump command printed for {name!r}.")
argvs = [c["argv"] for c in calls]
if argvs != [["--format=custom", nm] for nm in names]:
    die(f"the dump command should be called once per database, in order, with exactly the arguments ['--format=custom', NAME]. It was called with:\n  " + "\n  ".join(map(repr, argvs)))
if any(c["pw"] != PW for c in calls):
    die("the dump command did not get the password in its DUMPDB_PASSWORD environment variable.")
if PW in out or PW in err:
    die("the password appears in the script's output or logs.")
for name in names:
    if name not in err:
        die(f"at the default log level, stderr should have a line about each database; nothing mentions {name!r}. stderr:\n{err[-1500:]}")

# 2. log level from the environment
d, cfg, rundir = case(["orders", "billing"])
code, out, err, _, _ = run(d, rundir, env={"DBBACKUP_LOG_LEVEL": "WARNING"})
if code != 0:
    die(f"DBBACKUP_LOG_LEVEL=WARNING: exit {code}, want 0. stderr:\n{err[-1500:]}")
summary("DBBACKUP_LOG_LEVEL=WARNING", out, ["orders", "billing"], [])
if err.strip():
    die(f"with DBBACKUP_LOG_LEVEL=WARNING a fully successful run should write nothing to stderr, got:\n{err[-800:]}")

# 3. a failing dump and a hung dump, over yesterday's good dumps
old = {"out/orders.dump": b"OLD-ORDERS", "out/billing.dump": b"OLD-BILLING"}
d, cfg, rundir = case(["orders", "billing", "audit"], files=old)
code, out, err, took, calls = run(d, rundir, fail=["orders"], slow=["billing"])
if code != 1:
    die(f"one dump failed and one timed out: exit {code}, want 1. stderr:\n{err[-1500:]}")
if took > 15:
    die(f"the run took {took:.0f}s with timeout_seconds = 2; a hung dump must be stopped after timeout_seconds.")
summary("one failed, one timed out", out, ["audit"], ["orders", "billing"])
if (cfg / "out" / "orders.dump").read_bytes() != b"OLD-ORDERS":
    die("orders' dump failed, and orders.dump no longer holds the previous good dump. A failed dump must leave the old file alone.")
if (cfg / "out" / "billing.dump").read_bytes() != b"OLD-BILLING":
    die("billing's dump timed out, and billing.dump no longer holds the previous good dump.")
if (cfg / "out" / "audit.dump").read_bytes() != body("audit"):
    die("audit comes after two failures and should still be dumped.")
if files_in(cfg / "out") != ["audit.dump", "billing.dump", "orders.dump"]:
    die(f"output_dir holds {files_in(cfg / 'out')}: temporary or partial files were left behind.")
for c in calls:
    if c["argv"][-1] == "billing" and alive(c["pid"]):
        os.kill(c["pid"], signal.SIGKILL)
        die("the hung dump command for billing was still running after dbbackup.py exited. Kill it on timeout.")
if "orders" not in err or "connection to server lost" not in err:
    die(f"the log should name the failed database and include the dump command's error ('connection to server lost'). stderr:\n{err[-1500:]}")
if "billing" not in err:
    die("the log should say that billing timed out.")

# 4. a failure with no previous dump leaves nothing behind
d, cfg, rundir = case(["fresh"])
code, out, err, _, _ = run(d, rundir, fail=["fresh"])
if code != 1:
    die(f"a single failed dump: exit {code}, want 1.")
summary("a single failed dump", out, [], ["fresh"])
if files_in(cfg / "out"):
    die(f"a failed dump with no previous file should leave output_dir empty, found {files_in(cfg / 'out')}")

# 5. default config file in the cwd, absolute output_dir
d, cfg, rundir = case(["orders"], out=json.dumps(str(T / "abs-out")))
code, out, err, _, _ = run(d, cfg, config=False)
if code != 0 or (T / "abs-out" / "orders.dump").read_bytes() != body("orders"):
    die(f"with no DBBACKUP_CONFIG, dbbackup.toml in the current directory should be used, and an absolute output_dir honoured. exit {code}, stderr:\n{err[-800:]}")

# 6. configuration errors: exit 2, nothing on stdout, a message on stderr, no dump attempted
def config_error(desc, databases, extra="", env=None, config=True, raw=None):
    d, cfg, rundir = case(databases, extra=extra)
    if raw is not None:
        (cfg / "dbbackup.toml").write_text(raw)
    code, out, err, _, calls = run(d, rundir, env=env, config=config)
    if code != 2:
        die(f"{desc}: exit {code}, want 2 (configuration error). stderr:\n{err[-800:]}")
    if out.strip():
        die(f"{desc}: stdout must be empty on a configuration error, got:\n{out[:500]}")
    if not err.strip():
        die(f"{desc}: say what is wrong on stderr.")
    if calls:
        die(f"{desc}: no dump should be attempted when the configuration is invalid, but the dump command ran {len(calls)} time(s).")
    if (cfg / "out").exists() and files_in(cfg / "out"):
        die(f"{desc}: files were written although the configuration is invalid.")

config_error("DBBACKUP_CONFIG names a file that doesn't exist", ["a"], env={"DBBACKUP_CONFIG": str(T / "nope.toml")})
config_error("no dbbackup.toml in the current directory", ["a"], config=False)
config_error("the config file is not valid TOML", ["a"], raw='databases = ["a"\n')
config_error("the config has no databases key", None)
config_error("databases is not a list of strings", None, extra="databases = \"orders\"\n")
config_error("a database name with a slash ('../escape')", ["orders", "../escape"])
config_error("a database name starting with a dot", ["orders", ".hidden"])
config_error("an empty database name", ["orders", ""])
config_error("timeout_seconds is negative", ["orders"], raw='output_dir = "out"\ntimeout_seconds = -5\ndatabases = ["orders"]\n')
config_error("timeout_seconds is a string", ["orders"], raw='output_dir = "out"\ntimeout_seconds = "soon"\ndatabases = ["orders"]\n')
config_error("dump_command is not on PATH", ["orders"], extra='dump_command = "no-such-dumper"\n')
config_error("DBBACKUP_PASSWORD is not set", ["orders"], env={"DBBACKUP_PASSWORD": None})
print("ok")
PY

info "running dbbackup.py against a fake dump command (a few seconds)"
python3 "$T/check.py" "$T" "$W/dbbackup.py" 2>"$T/.err" >/dev/null; rc=$?
if [ $rc -ne 0 ]; then
    sed 's/^/    /' "$T/.err" | head -n 30 >&2
    fail "dbbackup.py does not meet the contract."
fi
pass "dumps are safe from the shell, atomic, time-limited, logged to stderr, and failures and bad configs exit non-zero."
