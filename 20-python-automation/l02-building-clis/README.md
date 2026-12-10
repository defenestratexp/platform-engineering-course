# l02 Building CLIs: argparse, click and Typer, output formats, dry runs, signals

By the end you can build a multi-command CLI with `argparse`, explain when `click` or `Typer`
is worth the dependency, accept global options before or after the subcommand, offer table
output for people and JSON for pipes, make a command idempotent and give it a `--dry-run`,
stop a long-running command cleanly on Ctrl-C or `SIGTERM`, survive `| head`, and test the
whole CLI by calling one function.

## Why it matters on a platform team

A platform team's CLIs are run by people at a terminal and by programs: CI jobs, cron,
Kubernetes Jobs, other people's scripts. People need help text, readable tables, a dry run
before anything destructive, and a tool that doesn't leave a half-finished change when they
press Ctrl-C. Programs need stable JSON, exit codes they can branch on, and a command they can
re-run safely after a failure. [03 l04](../../03-go-devops-tooling/l04-cli-tools/) built
the same kind of tool in Go; this lesson is the Python way, with Python's own traps.

## Concepts

### `argparse`: the standard library parser

```python
import argparse


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="quotactl", description="Manage namespace quotas.")
    p.add_argument("--file", help="quota file (default: $QUOTACTL_FILE or quotas.json)")
    p.add_argument("-o", "--output", choices=["table", "json"], help="output format")
    sub = p.add_subparsers(dest="command", required=True, metavar="COMMAND")

    ls = sub.add_parser("list", help="list quotas")
    ls.add_argument("--team", help="only this team's namespaces")

    st = sub.add_parser("set", help="set a namespace's CPU quota")
    st.add_argument("namespace")
    st.add_argument("--cpu", type=int, required=True, help="CPU cores, >= 0")
    st.add_argument("--dry-run", action="store_true", help="show the change, write nothing")
    return p
```

What `parse_args` does for you:

- **Types and validation.** `type=int` converts the string and rejects `--cpu many` with a
  usage error. `type` can be any callable that takes a string and returns a value or raises
  `ValueError` / `argparse.ArgumentTypeError`, so a range check is a small function:

  ```python
  def percent(s: str) -> int:
      n = int(s)
      if not 0 <= n <= 100:
          raise argparse.ArgumentTypeError(f"{n} is not between 0 and 100")
      return n
  ```

- **`choices`**, **`required=True`**, **`action="store_true"`** for boolean flags (no value:
  `--dry-run`, never `--dry-run true`), `action="append"` for repeatable flags, and
  `add_mutually_exclusive_group()` for "`--enabled` or `--disabled`, not both".
- **Errors and help.** On a bad argument it prints usage and the error to **stderr** and
  exits with status **2**. `-h`/`--help` prints help to stdout and exits **0**. Both happen
  through `SystemExit`, which you'll meet again in tests.
- **Subcommands.** `add_subparsers(dest="command")` puts the chosen subcommand's name in
  `args.command`. A common pattern sets a handler per subparser with
  `st.set_defaults(func=cmd_set)` and then calls `args.func(args)`.
- **Abbreviations.** By default `argparse` accepts any unambiguous prefix of a long option
  (`--dry` for `--dry-run`). Pass `allow_abbrev=False` if a future option could make today's
  abbreviation ambiguous in someone's script.

### Global options after the subcommand

People type `quotactl list -o json` as often as `quotactl -o json list`. With the parser
above, only the second works: options added to the main parser are only recognised *before*
the subcommand, and `list -o json` fails with `unrecognized arguments: -o json`.

The usual fix is a **parent parser** holding the shared options, added to the main parser
*and* to every subparser. There is a trap: when the same option is defined on both, the
subparser's default overwrites the value the main parser already parsed, so
`quotactl -o json list` silently becomes table output again. Give the shared options
`default=argparse.SUPPRESS` so an option that wasn't given leaves no attribute at all, and
apply your real defaults afterwards:

```python
common = argparse.ArgumentParser(add_help=False)
common.add_argument("--file", default=argparse.SUPPRESS)
common.add_argument("-o", "--output", choices=["table", "json"], default=argparse.SUPPRESS)

p = argparse.ArgumentParser(prog="quotactl", parents=[common])
sub = p.add_subparsers(dest="command", required=True)
ls = sub.add_parser("list", parents=[common])
...
args = p.parse_args(argv)
output = getattr(args, "output", None)     # None means "not given on the command line"
```

Knowing whether a flag was *given* (not just what its value is) is also what you need for
precedence: flag > environment > config file > default. `getattr(args, "output", None) is
None` means "fall back to `$QUOTACTL_OUTPUT`".

### `click` and `Typer`

Two third-party libraries dominate. Both build the parser from your functions instead of from
`add_argument` calls.

```python
# click 8.x
import click


@click.group()
@click.option("-o", "--output", type=click.Choice(["table", "json"]), default="table")
@click.pass_context
def cli(ctx: click.Context, output: str) -> None:
    ctx.obj = {"output": output}


@cli.command("set")
@click.argument("namespace")
@click.option("--cpu", type=click.IntRange(min=0), required=True)
@click.option("--dry-run", is_flag=True)
@click.pass_obj
def set_quota(obj: dict, namespace: str, cpu: int, dry_run: bool) -> None:
    click.echo(f"{namespace} cpu={cpu} dry_run={dry_run} output={obj['output']}")
```

```python
# Typer 0.x: the type hints are the interface
from typing import Annotated

import typer

app = typer.Typer()


@app.command("set")
def set_quota(
    namespace: str,
    cpu: Annotated[int, typer.Option(min=0)],
    dry_run: Annotated[bool, typer.Option("--dry-run")] = False,
) -> None:
    print(f"{namespace} cpu={cpu} dry_run={dry_run}")
```

| | `argparse` | `click` | `Typer` |
|---|---|---|---|
| Install | standard library | one package | Typer plus click (and optional `rich`) |
| Style | build a parser object, then dispatch | decorators on functions | type hints on functions |
| Strengths | no dependency (scripts copied to hosts, minimal images); full control | mature, composable groups, `CliRunner` for tests, shell completion, prompts, env var options (`envvar=`) | least code; types double as validation and help |
| Watch for | more code; global-options-after-subcommand needs the trick above | group options must come **before** the subcommand; interface and logic mixed if you're not careful | another layer over click; its behaviour follows click's |

A reasonable rule: `argparse` for scripts that must run on a bare Python, `click` or `Typer`
for a tool that ships as a package with dependencies anyway. In every case, keep the real
work in plain functions that the command handlers call, so the logic can be tested without the
CLI layer. Both libraries exit with status 2 on usage errors, like `argparse`.

### Output for people and for programs

Same rule as every tool in this course: **data to stdout, everything else to stderr**, and
offer a machine format.

```python
import json
import sys


def render(rows: list[dict], output: str) -> None:
    if output == "json":
        json.dump({"items": rows}, sys.stdout, indent=2, sort_keys=True)
        sys.stdout.write("\n")
        return
    headers = ["NAMESPACE", "CPU", "TEAM"]
    table = [headers] + [[r["namespace"], str(r["cpu"]), r["team"]] for r in rows]
    widths = [max(len(row[i]) for row in table) for i in range(len(headers))]
    for row in table:
        print("  ".join(cell.ljust(w) for cell, w in zip(row, widths)).rstrip())
```

- **JSON shape is a contract.** Wrap lists in an object (`{"items": [...]}`) so you can add
  fields later without breaking callers, sort for stable output, and never mix log lines into
  it.
- **Tables are for people**: sorted, aligned, no colours when stdout isn't a terminal
  (`sys.stdout.isatty()`). Some tools pick JSON automatically when stdout is a pipe; if you do,
  still let `-o` override it.
- **Errors**: one clear line on stderr, a non-zero exit code, and **nothing on stdout**. Build
  the output first and print it only once nothing can fail, so a caller never parses half a
  table.

### `| head` and `BrokenPipeError`

`quotactl list | head -n 3` reads three lines and exits. Your next write to the closed pipe
fails. Python ignores `SIGPIPE` at startup, so instead of dying quietly like a C program,
the write raises `BrokenPipeError`, and the user gets a traceback on stderr for a command that
did exactly what they asked. Handle it at the top level:

```python
import os
import sys


def entrypoint() -> None:
    try:
        code = main()
        sys.stdout.flush()
    except BrokenPipeError:
        # the reader went away: point stdout at /dev/null so the interpreter's final
        # flush at exit doesn't raise again, then exit quietly
        devnull = os.open(os.devnull, os.O_WRONLY)
        os.dup2(devnull, sys.stdout.fileno())
        code = 1
    sys.exit(code)
```

### Dry runs and idempotency

An **idempotent** command gives the same end state however many times you run it: `set
--cpu 8` on a namespace that already has 8 changes nothing and succeeds. It makes retries
safe (a CI job that died halfway just runs again) and makes "what would change?" a real
question. The shape that gives you both properties:

1. Read the current state.
2. Compute the desired state from current state and arguments, as a pure function.
3. Compare. If they're equal: report "unchanged", write nothing, exit `0`.
4. If `--dry-run`: report what would change, write nothing, exit `0`.
5. Otherwise apply the change (atomically, see [l01](../l01-platform-scripts/)) and report it.

"Write nothing" when nothing changed matters more than it looks: rewriting an unchanged file
bumps its modification time, fires file watchers, creates a noisy commit or triggers a
reconcile. Kubernetes has the same idea server-side: `kubectl apply` on an unchanged manifest
is a no-op, and `--dry-run=server` asks the API server to run every check without storing
anything.

### Signals: Ctrl-C and `SIGTERM`

How Python treats the two signals you'll meet:

- **`SIGINT`** (Ctrl-C): Python installs a handler at startup that raises
  `KeyboardInterrupt` in the main thread at the next bytecode boundary. A `time.sleep` in
  progress is cut short. If nothing catches it, you get a traceback and exit status 1.
- **`SIGTERM`** (what `kill`, systemd and Kubernetes send to ask a process to stop): Python
  installs **no** handler, so the process dies immediately with no cleanup, no `finally`, no
  `atexit`. A temp file stays behind; a half-applied change stays half-applied. The exit
  status the parent sees is "killed by signal 15" (`-15` from `subprocess`, `143` from a
  shell).

To stop cleanly on both, turn `SIGTERM` into an exception like `SIGINT`, catch both at one
place, and exit with the conventional `128 + signal number`:

```python
import signal
import sys
import time


class Interrupted(Exception):
    def __init__(self, signum: int) -> None:
        self.signum = signum


def _raise(signum: int, frame: object) -> None:
    raise Interrupted(signum)


def main() -> int:
    signal.signal(signal.SIGTERM, _raise)
    signal.signal(signal.SIGINT, _raise)       # replaces the KeyboardInterrupt handler
    try:
        for step in range(1, 6):
            time.sleep(2)                       # interrupted at once by either signal
            print(f"step {step} done", flush=True)
    except Interrupted as e:
        print(f"stopped by signal {e.signum}", file=sys.stderr)
        return 128 + e.signum                   # 130 for SIGINT, 143 for SIGTERM
    return 0
```

The exception can arrive **between any two bytecodes**, including in the middle of writing a
file. That's why each step should be atomic (temp file + `os.replace`, cleaning the temp file
up in `except BaseException`/`finally`): whenever the signal lands, the state on disk is one
complete step. If a critical section must not be interrupted at all, record the signal in the
handler (set a flag) instead of raising, and check the flag between steps; then make sure every
wait in the loop is short or wakes up on the flag.

In Kubernetes, `SIGTERM` is followed by `SIGKILL` after `terminationGracePeriodSeconds` (30 s
by default), so "stop cleanly" also means "stop soon".

### Testing a CLI

Because `main(argv)` returns an exit code, a test calls it directly. pytest's `capsys`
captures stdout and stderr; `argparse`'s exits arrive as `SystemExit`:

```python
import pytest

import quotactl


def test_list_json(tmp_path, capsys, monkeypatch):
    f = tmp_path / "quotas.json"
    f.write_text('{"quotas": [{"namespace": "web", "cpu": 4, "team": "shop"}]}')
    monkeypatch.delenv("QUOTACTL_OUTPUT", raising=False)
    assert quotactl.main(["--file", str(f), "list", "-o", "json"]) == 0
    assert '"namespace": "web"' in capsys.readouterr().out


def test_bad_cpu_is_usage_error(capsys):
    with pytest.raises(SystemExit) as e:
        quotactl.main(["set", "web", "--cpu", "many"])
    assert e.value.code == 2
    assert "invalid int value" in capsys.readouterr().err
```

[l05](../l05-testing-with-pytest/) goes deep on pytest; `click.testing.CliRunner` and
`typer.testing.CliRunner` do the same job for those libraries.

## Try it

Standard library only; Python 3.12+.

```bash
mkdir -p /tmp/m20-l02 && cd /tmp/m20-l02
cat > sig.py <<'EOF'
import signal, sys, time

class Interrupted(Exception):
    def __init__(self, signum): self.signum = signum

def _raise(signum, frame): raise Interrupted(signum)

if len(sys.argv) > 1:
    signal.signal(signal.SIGTERM, _raise)
    signal.signal(signal.SIGINT, _raise)
try:
    for i in range(30):
        time.sleep(1)
except Interrupted as e:
    print("clean stop", file=sys.stderr)
    sys.exit(128 + e.signum)
EOF
python3 sig.py & sleep 1; kill -TERM $!; wait $!; echo "no handler: $?"
python3 sig.py handle & sleep 1; kill -TERM $!; wait $!; echo "handler: $?"
python3 sig.py handle & sleep 1; kill -INT $!; wait $!; echo "SIGINT: $?"
```

Expect `no handler: 143` with no message (the process was killed outright, so the shell
reports 128 + 15), then `clean stop` and `handler: 143`, then `clean stop` and `SIGINT: 130`.
In the last two the exit code came from your code, after your cleanup could run.

Now the broken pipe:

```bash
python3 -c 'for i in range(100000): print(i)' | head -n 2
python3 -c '
import os, sys
try:
    for i in range(100000): print(i)
    sys.stdout.flush()
except BrokenPipeError:
    os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno()); sys.exit(1)
' | head -n 2
cd / && rm -rf /tmp/m20-l02
```

The first prints `0`, `1` and then a `BrokenPipeError` traceback; the second prints just `0`
and `1`.

## Common mistakes

- **Global options only before the subcommand**: `tool list -o json` fails with
  `unrecognized arguments`. Add them to a parent parser on every subparser.
- **Parent-parser defaults clobbering the global value**: `tool -o json list` prints a table.
  Use `default=argparse.SUPPRESS`.
- **`--dry-run true`**: with `store_true` the flag takes no value; `true` becomes a stray
  positional and the parse fails. Booleans are presence flags.
- **Errors printed to stdout** with `print`, or a partial table printed before the error.
- **`sys.exit()` deep in the code**: it raises `SystemExit`, which skips your error handling
  in surprising places and makes functions awkward to test. Return codes up to `main`.
- **Catching `Exception` around everything**: `KeyboardInterrupt` and `SystemExit` derive
  from `BaseException`, so they pass through, but so does nothing useful: the user gets "error"
  with no detail. Catch specific exceptions where you can act on them.
- **No `SIGTERM` handler**: works with Ctrl-C at your desk, leaves temp files and half-done
  changes when Kubernetes stops the pod.
- **Rewriting a file that didn't change**: not idempotent in practice; watchers and Git see a
  change every run.
- **Secrets as flags**: visible in `ps` and shell history. Read them from the environment or a
  file.

## Check yourself

1. Why does `tool -o json list` print a table when `-o` is defined on both the main parser and
   the `list` subparser with `default="table"`, and how do you fix it?
2. What exit code does `argparse` use for an unknown flag, and how does it get there?
3. A user runs `tool list | head -1` and reports a traceback. What raised it and why doesn't a
   C program have the same problem?
4. Your `ramp` command is killed by Kubernetes during a rollout. With no `SIGTERM` handler,
   what happens to a `finally:` block and to the temp file of a write in progress?
5. What makes a `set` command idempotent, and how does `--dry-run` fit into the same code?
6. When would you choose `argparse` over `Typer` for a new tool?

<details>
<summary>Answers</summary>

1. The main parser sets `output="json"`, then the subparser applies its own default and sets
   `output="table"` over it. Define the shared options with `default=argparse.SUPPRESS` so an
   absent option sets nothing, and apply the default after parsing.
2. `2`. The parser calls `parser.error()`, which prints usage and the message to stderr and
   calls `sys.exit(2)`, which raises `SystemExit(2)`.
3. The write after `head` exited got `EPIPE`, which Python turns into `BrokenPipeError`
   because it ignores `SIGPIPE`. A C program keeps the default `SIGPIPE` action and is killed
   silently by the signal. Catch `BrokenPipeError` at the top, redirect stdout to `/dev/null`
   and exit.
4. Neither runs: the process is terminated by the signal's default action without running any
   Python code. `finally` blocks are skipped and the temp file stays on disk. A handler that
   raises an exception makes both run.
5. Computing the desired state from the current state, comparing, and doing nothing (no write,
   exit 0) when they're equal. `--dry-run` is the same path stopping after the comparison:
   report what would change, and skip the write.
6. When it has to run on a bare Python with no dependencies (copied to hosts, run from a
   minimal image, used in bootstrap), or when you want full control over parsing. When the tool
   ships as a package with dependencies anyway, `Typer` or `click` saves code.

</details>

## Further reading

- *Python for DevOps* (Gift, Behrman, Deza, Gheorghiu): ch. 3, "Working with the Command Line"
  (`argparse`, `click` and `fire` compared).
- *Python Testing with pytest*, 2nd ed. (Okken): ch. 12, "Testing Scripts and Applications"
  (importable scripts, `capsys`, Typer's `CliRunner`).
- Python docs: [argparse](https://docs.python.org/3/library/argparse.html) (especially
  "parents" and "Sub-commands"), [signal](https://docs.python.org/3/library/signal.html)
  (including "Note on SIGPIPE").
- [click documentation](https://click.palletsprojects.com/) and
  [Typer documentation](https://typer.tiangolo.com/).
- [Command Line Interface Guidelines](https://clig.dev/).
