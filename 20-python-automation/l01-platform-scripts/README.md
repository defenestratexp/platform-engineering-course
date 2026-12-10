# l01 Python for platform scripts: layout, subprocess, logging, config

By the end you can decide when a job belongs in Python rather than Bash or Go, lay out a
small Python project with `pyproject.toml` and a virtual environment, work with files through
`pathlib` and write them atomically, run other programs with `subprocess` without opening a
shell-injection hole or hanging forever, return exit codes a scheduler can act on, log to
stderr with `logging` instead of `print`, and load configuration from the environment and a
TOML file.

## Why it matters on a platform team

Most platform Python is not an application. It's the backup wrapper in a CronJob, the script
that rotates a credential, the glue between `gcloud`, `kubectl` and an internal API. These
scripts run unattended, so the questions that matter are: does it fail loudly, can it hang,
can a strange input make it do something else, and will the person paged at 3 a.m. find out
what happened from its output? A script that exits `0` after a failed dump is worse than no
script, because everyone believes the backups exist.

## Concepts

### Python, Bash or Go?

| Reach for | When |
|---|---|
| Bash | A short, linear sequence of commands with little logic: run A, then B, stop on error (`set -euo pipefail`). Once you need data structures, parsing JSON, or error handling beyond "stop", it's time to move. |
| Python | Logic plus glue: parse JSON or YAML, call HTTP APIs and cloud SDKs, run commands and react to their results, transform data. Fast to write, rich SDKs (every cloud ships a Python one first), easy to read. The cost: a runtime and dependencies to install wherever it runs. |
| Go | A tool other teams install, a long-running controller, anything that must ship as one static binary or handle real concurrency. Slower to write, faster and simpler to distribute (see [03 l10](../../03-go-devops-tooling/l10-distributing-tools/)). |

A common path: a Bash one-liner grows into a Python script, and a Python script that a dozen
teams depend on becomes a Go CLI. Each move is fine. Writing the Python version well is what
this module is about.

### A project, not a loose file

Even a one-file script gets a directory, a `pyproject.toml` and a virtual environment once
it has a dependency or more than one person runs it:

```
diskreport/
  pyproject.toml
  src/diskreport/__init__.py
  src/diskreport/cli.py
  tests/test_cli.py
```

```toml
[project]
name = "diskreport"
version = "0.1.0"
requires-python = ">=3.12"
dependencies = ["pyyaml==6.0.4"]

[project.scripts]
diskreport = "diskreport.cli:main"

[build-system]
requires = ["setuptools>=75"]
build-backend = "setuptools.build_meta"
```

- **`pyproject.toml`** is the one file that describes the project: its name and version, the
  Python it needs, its dependencies, its command-line entry points, and how to build it. Tool
  settings (pytest, ruff, mypy) live in it too, under `[tool.*]`. `setup.py` and `setup.cfg`
  are the older way; you'll still meet them.
- **The `src/` layout** puts the package one level down so tests run against the *installed*
  package, not whatever happens to be in the current directory. It catches "works on my
  machine because the file was next to the test" early.
- **A virtual environment** (venv) is a directory with its own `python` and its own
  `site-packages`. `python3 -m venv .venv` creates it; `.venv/bin/python` (or `source
  .venv/bin/activate`, which only puts `.venv/bin` first on `PATH`) uses it. Installing into
  a venv never touches the system Python, which on most Linux distributions is part of the OS
  and refuses `pip install` outright (PEP 668, "externally managed environment"). Never
  `sudo pip`.
- **`pip install -e .`** installs your project in *editable* mode: the venv points at your
  source tree, so edits take effect without reinstalling, and the `diskreport` command from
  `[project.scripts]` appears in `.venv/bin/`. [l06](../l06-shipping-python-tools/) covers
  packaging and locking properly.
- **`uv`** is a fast, single-binary replacement for `venv` + `pip` + lock files (`uv venv`,
  `uv pip install`, `uv lock`, `uv run`). Many teams have moved to it. Everything in this
  module works with the standard `venv` and `pip`, which are always there.

### The shape of a script

```python
#!/usr/bin/env python3
"""Report which mounts are over a usage threshold."""

import logging
import sys

log = logging.getLogger("diskreport")


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    ...
    return 0


if __name__ == "__main__":
    sys.exit(main())
```

- Everything at module top level runs on `import`. The `if __name__ == "__main__":` guard
  means the file does its work only when run directly, so a test (or another tool) can
  `import` it and call `main([...])` with no side effects.
- `main` **returns** an exit code and the guard passes it to `sys.exit`. This is the Python
  version of [03 l04](../../03-go-devops-tooling/l04-cli-tools/)'s `run(args, ...) int`:
  the whole program becomes a function you can call from a test.
- An uncaught exception prints a traceback to stderr and exits with status `1`. That's a
  reasonable default for bugs. For *expected* failures (a missing config file, a command
  that failed) catch the exception where you can say something useful and return an exit
  code you chose.

### Exit codes

The process exit status is the only thing cron, a Kubernetes Job, CI or a calling script
reliably looks at. Pick them deliberately and document them:

| Code | Conventional meaning |
|---|---|
| `0` | success |
| `1` | the work failed (a dump failed, a check found problems) |
| `2` | usage or configuration error: the tool was called wrongly, nothing was attempted |
| `128 + N` | killed by signal N (`130` for Ctrl-C, `143` for `SIGTERM`) |

A Kubernetes Job retries on non-zero, and a CronJob's history shows failures, so "partial
success" must be a non-zero exit, with the details in the log.

### `pathlib`: paths as objects

```python
from pathlib import Path

base = Path("/var/backups") / "db"          # / joins, no string concatenation
base.mkdir(parents=True, exist_ok=True)       # mkdir -p
for p in sorted(base.glob("*.dump")):         # sorted: glob order is arbitrary
    print(p.name, p.stat().st_size)
cfg = Path(__file__).resolve().parent / "defaults.toml"   # relative to the script, not the cwd
text = cfg.read_text(encoding="utf-8")
```

The cwd is wherever the caller happened to be: cron starts in `$HOME`, a container in its
`WORKDIR`. Resolve relative paths against something you control: the config file's directory
or the script's own location.

**Atomic writes.** `path.write_text(...)` truncates the file first and then writes. If the
process dies halfway, readers see half a file, and the previous good version is gone. The
safe pattern writes a temporary file **in the same directory** and renames it over the target:

```python
import os
import tempfile


def write_atomic(path: Path, data: bytes) -> None:
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)          # atomic on POSIX within one filesystem
    except BaseException:
        os.unlink(tmp)
        raise
```

`os.replace` is a `rename(2)`: other processes see either the old file or the new one, never
a mix. It only works within one filesystem, which is why the temp file goes next to the
target and not in `/tmp`. `except BaseException` also covers Ctrl-C (`KeyboardInterrupt`), so
no temp file is left behind. [03 l01](../../03-go-devops-tooling/l01-files-filesystem/) has
the same idea in Go.

### `subprocess` done safely

`subprocess.run` starts a program, waits for it and returns a `CompletedProcess`. What
happens underneath: Python creates pipes if you asked to capture output, forks, and the child
`exec`s the program **directly**, with the list you gave as its `argv`. No shell is involved,
so nothing in the arguments is interpreted: spaces, `;`, `$(...)` and quotes reach the program
as plain characters.

```python
import subprocess

result = subprocess.run(
    ["kubectl", "get", "deploy", name, "-n", namespace, "-o", "json"],
    capture_output=True,   # collect stdout and stderr through pipes
    text=True,             # decode bytes to str (UTF-8 by default in 3.12 locales)
    check=True,            # non-zero exit -> CalledProcessError
    timeout=30,            # seconds; then the child is killed -> TimeoutExpired
)
data = json.loads(result.stdout)
```

Each argument earns its place:

- **A list, never `shell=True` with input in it.** `subprocess.run(f"pg_dump {db} >
  {out}", shell=True)` hands the string to `/bin/sh`. A database called `x; rm -rf ~` is now
  two commands. Quoting it yourself is a losing game; `shlex.quote` exists but the real fix is
  not to have a shell. If you need a pipeline, run two processes, or do the second half in
  Python.
- **`check=True`.** Without it a failing command returns normally with a non-zero
  `returncode` that nobody looks at. `kubectl` failing then looks exactly like `kubectl`
  printing nothing. With it you get `CalledProcessError`, carrying `returncode`, `stdout` and
  `stderr`, which you catch where you can handle it.
- **`timeout=`.** Without it a hung child (a DNS stall, a prompt waiting for a password)
  hangs your script forever, and a CronJob with `concurrencyPolicy: Forbid` then never runs
  again. On timeout `run` kills the child (`SIGKILL`), waits for it, and raises
  `TimeoutExpired`.
- **Output to a file instead of memory.** For big output (a database dump) pass an open file
  as `stdout=`: the child writes straight into it and Python never holds the data.
  `capture_output=True` would buffer all of it in memory.
- **`env=`** sets the child's environment. Pass secrets this way (`env={**os.environ,
  "PGPASSWORD": pw}`), never as arguments: every user on the host can read any process's
  arguments with `ps`, and they end up in logs and shell history.
- **A negative `returncode`** means the child was killed by a signal: `-9` is `SIGKILL`
  (often the OOM killer), `-15` is `SIGTERM`.

One trap with timeouts: `run` kills only the child it started. If that child is a shell
script that started its own children, they can survive the kill and keep your stdout pipe
open, and `run` then waits on the pipe. For commands that spawn helpers, start them in their
own session (`start_new_session=True`) and kill the whole process group on timeout with
`os.killpg`. [03 l05](../../03-go-devops-tooling/l05-automating-commands/) shows the same
problem in Go.

When a command isn't installed, `run` raises `FileNotFoundError` before anything starts.
`shutil.which("kubectl")` lets you check up front and fail with a clear message.

### `logging`, not `print`

Two different audiences read a script's output. **stdout** is for data: what a caller pipes
into `jq` or parses. **stderr** is for people: progress, warnings, errors. `print` writes to
stdout by default, so a `print("starting backup")` corrupts the JSON a caller expected.

```python
import logging
import os
import sys

log = logging.getLogger("dbbackup")


def setup_logging() -> None:
    logging.basicConfig(
        level=os.environ.get("DBBACKUP_LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
        stream=sys.stderr,
    )


log.info("dumped %s (%d bytes)", name, size)      # args, not an f-string
log.error("dump of %s failed: %s", name, err)
try:
    risky()
except OSError:
    log.exception("could not rotate %s", path)       # adds the traceback
```

- `logging.basicConfig` configures the **root** logger once, at startup, in `main`. Library
  code only calls `logging.getLogger(__name__)` and logs; it never configures handlers.
- Levels (`DEBUG` < `INFO` < `WARNING` < `ERROR` < `CRITICAL`) let the operator turn the
  noise up or down without a code change. `basicConfig(level=...)` accepts the level's name
  as a string.
- Pass values as arguments (`log.info("dumped %s", name)`), not pre-formatted f-strings: the
  message is only built if the level is enabled, and log aggregators can group lines by the
  unformatted template.
- In a container or a CronJob, logging to stderr **is** the logging setup: the runtime
  collects it. Don't write log files the platform can't see. Module 12 covers structured
  (JSON) logs; `logging` supports them with a custom `Formatter`.

### Configuration: environment and files

Twelve-factor style: settings that change between environments come from the environment.
Anything structured (a list of databases, per-target settings) goes in a file. TOML is the
easy choice in Python 3.11+, because the reader is in the standard library:

```python
import tomllib
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Config:
    output_dir: Path
    timeout: float
    targets: list[str]


def load_config(path: Path) -> Config:
    with path.open("rb") as f:          # tomllib wants binary mode
        raw = tomllib.load(f)           # raises tomllib.TOMLDecodeError
    out = Path(raw.get("output_dir", "out"))
    if not out.is_absolute():
        out = path.parent / out         # relative to the config file
    timeout = raw.get("timeout_seconds", 300)
    if not isinstance(timeout, (int, float)) or timeout <= 0:
        raise ValueError("timeout_seconds must be a positive number")
    targets = raw.get("targets")
    if not isinstance(targets, list) or not all(isinstance(t, str) for t in targets):
        raise ValueError("targets must be a list of strings")
    return Config(out, float(timeout), targets)
```

- **Validate at the edge.** Turn the raw dict into a typed object once, at startup, and fail
  with a precise message (exit `2`) before doing any work. Code further in can trust the
  `Config`.
- **Precedence** is usually flag > environment > file > default, as in
  [03 l04](../../03-go-devops-tooling/l04-cli-tools/). `os.environ.get("X")` returns `None`
  when unset; decide whether an empty string counts as set.
- **Secrets** come from the environment or a mounted file, never from a flag or the config
  file in git. Don't log them, and don't put them in an exception message that ends up in a
  log.
- YAML and JSON configs work the same way; [l03](../l03-data-and-apis/) covers loading YAML
  safely.

## Try it

You need Python 3.12 or newer (`python3 --version`).

**1. A command that fails, with and without `check`:**

```bash
python3 -c '
import subprocess
r = subprocess.run(["ls", "/no/such/dir"], capture_output=True, text=True)
print("returncode", r.returncode, "| stderr:", r.stderr.strip())
subprocess.run(["ls", "/no/such/dir"], capture_output=True, check=True)
'
```

The first `run` returns normally with `returncode 2`. The second raises
`subprocess.CalledProcessError: Command '['ls', '/no/such/dir']' returned non-zero exit
status 2.` and the traceback ends the script with exit status `1`.

**2. The shell is the injection:**

```bash
mkdir -p /tmp/m20-try && cd /tmp/m20-try
name='x; touch INJECTED'
python3 -c "import subprocess,sys; subprocess.run(f'echo dumping {sys.argv[1]}', shell=True)" "$name"
ls
python3 -c "import subprocess,sys; subprocess.run(['echo', 'dumping', sys.argv[1]])" "$name"
```

The `shell=True` version prints `dumping x` and creates a file called `INJECTED`. The list
version prints `dumping x; touch INJECTED`, one argument, nothing executed.

**3. A timeout:**

```bash
time python3 -c '
import subprocess
try:
    subprocess.run(["sleep", "30"], timeout=1)
except subprocess.TimeoutExpired as e:
    print("timed out:", e)
'
```

It ends after about one second with `timed out: Command '['sleep', '30']' timed out after 1
seconds`, and `pgrep -f 'sleep 30'` shows the child is gone.

**4. Logs to stderr, data to stdout:**

```bash
cat > /tmp/m20-try/report.py <<'EOF'
import json
import logging
import os
import sys

log = logging.getLogger("report")


def main() -> int:
    logging.basicConfig(level=os.environ.get("LOG_LEVEL", "INFO"), stream=sys.stderr,
                        format="%(levelname)s %(message)s")
    log.info("collecting")
    json.dump({"mounts": ["/", "/var"]}, sys.stdout)
    print()
    log.warning("%s is %d%% full", "/var", 91)
    return 1


if __name__ == "__main__":
    sys.exit(main())
EOF
python3 /tmp/m20-try/report.py | python3 -m json.tool; echo "exit: ${PIPESTATUS[0]}"
LOG_LEVEL=WARNING python3 /tmp/m20-try/report.py 2>/dev/null
rm -rf /tmp/m20-try
```

The pipe into `json.tool` works because the log lines go to stderr (you still see them on
the terminal). `${PIPESTATUS[0]}` shows the script's own exit status, `1`. With
`LOG_LEVEL=WARNING` the `INFO` line disappears. Note `%%`: when a log call has arguments,
logging formats the message with `%`, so a literal percent sign is doubled.

## Common mistakes

- **`shell=True` with any outside value in the string**: injection, and breakage on the
  first name with a space.
- **No `check=True`**: the script carries on after a failed command and reports success.
- **No `timeout`**: a hung child hangs the CronJob, and with `concurrencyPolicy: Forbid` no
  later run starts either.
- **Redirecting with the shell (`> out.dump`)**: the shell truncates the file *before* the
  command runs, so a failed dump leaves an empty file where yesterday's good one was.
- **`print` for logs**: callers that parse stdout get garbage; `logging` to stderr fixes it.
- **Paths relative to the cwd**: works from your shell, fails from cron (`FileNotFoundError:
  [Errno 2] No such file or directory: 'config.toml'`).
- **Secrets as arguments** (`--password`): visible in `ps`, in `/proc/PID/cmdline`, and in
  any log that prints the command.
- **`except Exception: pass`** around the main loop: the script can no longer fail, so it can
  no longer tell you anything.
- **`pip install` into the system Python**: `error: externally-managed-environment`. Use a
  venv.

## Check yourself

1. A teammate wants to "fix" a script's injection bug by wrapping the database name in single
   quotes inside a `shell=True` string. Why isn't that enough, and what is the fix?
2. `subprocess.run(cmd, timeout=10)` was called on a shell script that starts a long
   `sleep` in a pipeline, and the script still hung for minutes. Why?
3. Your backup script loops over ten databases. The third one fails. What should happen to
   the other seven, and what should the exit code be?
4. Why does the temporary file in an atomic write live in the target's directory, not in
   `/tmp`?
5. A script logs with `log.info(f"token={token}")`. Name two problems.
6. When would you rewrite a working Python script in Go?

<details>
<summary>Answers</summary>

1. A name containing a single quote (`o'brien`, or `x'; rm -rf ~; '`) closes the quotes and
   you're back to injection; every quoting scheme has an escape. Remove the shell: pass a
   list of arguments so the name is one `argv` entry that nothing interprets.
2. `run` killed the shell it started, but the `sleep` it had spawned kept running and kept
   the stdout pipe open, so `run` waited on the pipe after the kill. Start the command with
   `start_new_session=True` and kill the process group (`os.killpg`) on timeout, or avoid
   shell wrappers that fork.
3. Carry on with the other seven (one bad database shouldn't block the rest), keep the
   previous dump of the failed one, log the failure with the reason, and exit non-zero (`1`)
   so the scheduler shows the run as failed.
4. `os.replace` is a `rename(2)`, which is atomic only within one filesystem; `/tmp` is often
   a different filesystem (tmpfs), and the rename would fail with `EXDEV` or fall back to a
   copy, which isn't atomic.
5. The secret goes into the log. And the f-string is built even when `INFO` is disabled, and
   the log system can't group lines by template. Log that a token was loaded, not its value,
   and use `log.info("...%s", value)` for other values.
6. When it has to be installed by many people or machines without a Python runtime, needs real
   concurrency or a long-running process with tight resource use, or has grown into a tool
   other teams depend on and needs a stable, typed interface. Not because it's "slow" for a
   job that mostly waits on the network.

</details>

## Further reading

- *Python for DevOps* (Noah Gift, Kennedy Behrman, Alfredo Deza, Grig Gheorghiu): ch. 2,
  "Automating Files and the Filesystem", and ch. 3, "Working with the Command Line"
  (`subprocess`, `os.environ`, the `__main__` guard). The book targets Python 3.7; the
  `pyproject.toml`, `tomllib` and `pathlib` material here is the current way.
- *Python Testing with pytest*, 2nd ed. (Brian Okken): Appendix 1, "Virtual Environments".
- Python docs: [subprocess](https://docs.python.org/3/library/subprocess.html) (especially
  "Security Considerations"), [pathlib](https://docs.python.org/3/library/pathlib.html),
  [logging HOWTO](https://docs.python.org/3/howto/logging.html),
  [tomllib](https://docs.python.org/3/library/tomllib.html),
  [venv](https://docs.python.org/3/library/venv.html).
- [Writing your pyproject.toml](https://packaging.python.org/en/latest/guides/writing-pyproject-toml/)
  (Python Packaging User Guide); [PEP 668](https://peps.python.org/pep-0668/) (externally
  managed environments).
- [uv documentation](https://docs.astral.sh/uv/).
