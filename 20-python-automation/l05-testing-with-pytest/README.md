# l05 Testing with pytest: fixtures, parametrize, fakes at the boundary, coverage

By the end you can write pytest tests that read like specifications, build test setup from
fixtures with the right scope, cover a table of cases with `parametrize`, use `tmp_path`,
`monkeypatch`, `capsys` and `caplog`, replace `subprocess` and HTTP at the right boundary
(and know which boundary that is), test a CLI end to end, read a coverage report for what it
does and doesn't tell you, and judge a test suite by whether it would catch a bug.

## Why it matters on a platform team

Platform scripts delete things: old backups, stale namespaces, unused disks. The bugs that
matter are off-by-one retention windows, a dry run that isn't, a path built one directory too
high, a failure that exits 0. None of them show up when you run the tool once by hand on a
quiet afternoon. Tests are how you change that script next quarter without fear, and how a
reviewer knows the "small refactor" didn't change behaviour.
[01 l12](../../01-go-core/l12-testing/) covers the same ideas with Go's `testing` package.

## Concepts

### pytest in one screen

```python
# tests/test_window.py
from datetime import date

from window import in_freeze


def test_inside_freeze():
    assert in_freeze(date(2026, 12, 24))


def test_day_after_freeze():
    assert not in_freeze(date(2027, 1, 3))
```

- **Discovery**: files named `test_*.py` (or `*_test.py`), functions named `test_*`, classes
  named `Test*` without an `__init__`. `pytest` with no arguments searches from the rootdir
  (or `testpaths`).
- **Plain `assert`**: pytest rewrites assert statements in test modules so a failure shows the
  values involved (`assert 3 == 4`, the differing list items, the dict keys that differ). No
  `assertEqual` family needed.
- **Exceptions**: `with pytest.raises(ValueError, match="must be >= 0"):`.
- **Useful flags**: `-v` (each test's name), `-x` (stop at the first failure), `-k expr` (run
  tests whose name matches), `--lf` (last failed), `-s` (don't capture output), `--pdb` (drop
  into the debugger on failure), `-q` (quiet), `--durations=5` (slowest tests).
- **Configuration** lives in `pyproject.toml`:

  ```toml
  [tool.pytest.ini_options]
  testpaths = ["tests"]
  pythonpath = ["src"]          # so tests can import your package without installing it
  addopts = "--strict-markers"
  markers = ["slow: takes more than a few seconds"]
  xfail_strict = true
  ```

**Failed vs error.** A test whose body raises (including a failed `assert`) is `FAILED`. A
test whose *fixture* raised during setup is `ERROR`. The distinction tells you where to look:
the code under test or the test's setup.

### Fixtures

A fixture is a function pytest runs for a test that asks for it by name, as a parameter.
Everything before `yield` is setup, the yielded value is what the test gets, and everything
after `yield` is teardown, which runs even when the test fails:

```python
import pytest


@pytest.fixture
def backup_dir(tmp_path):
    d = tmp_path / "backups"
    d.mkdir()
    for day in ("20261201", "20261202", "20261203"):
        (d / f"orders-{day}T020000Z.dump").write_text("x")
    yield d
    # teardown would go here; tmp_path cleans itself up


def test_lists_three(backup_dir):
    assert len(list(backup_dir.glob("*.dump"))) == 3
```

- **Fixtures use fixtures.** `backup_dir` asks for the built-in `tmp_path`. Build setup from
  small pieces rather than one giant fixture.
- **Scope** (`scope="function"` (default), `"class"`, `"module"`, `"package"`, `"session"`)
  decides how often setup runs. Use a wide scope for something expensive and read-only (a
  started fake server, a parsed corpus) and the default for anything a test might change. A
  fixture can only use fixtures of the same or wider scope.
- **Shared state is the classic trap**: a session-scoped mutable object makes tests pass alone
  and fail together, depending on order. The fix is layering: a session fixture that creates
  the expensive thing, and a function fixture that resets it before each test.
- **`conftest.py`** in a test directory makes its fixtures available to every test in that
  directory and below, with no import. Never import `conftest`.
- **Factory fixtures** return a function, when tests need several variations:

  ```python
  @pytest.fixture
  def make_backup(tmp_path):
      def make(db: str, stamp: str):
          p = tmp_path / f"{db}-{stamp}Z.dump"
          p.write_text("x")
          return p
      return make
  ```

- `pytest --fixtures` lists every fixture visible from a directory; `--setup-show` prints
  each fixture's setup and teardown as tests run.

### The built-in fixtures you'll use every day

| Fixture | What it gives you |
|---|---|
| `tmp_path` | a fresh `pathlib.Path` directory per test (`tmp_path_factory` for wider scopes) |
| `monkeypatch` | `setenv`/`delenv`, `setattr`/`delattr`, `chdir`, `syspath_prepend`, all undone after the test |
| `capsys` | captured stdout and stderr: `out, err = capsys.readouterr()` |
| `caplog` | captured log records: `caplog.records`, `caplog.text`, `caplog.set_level(logging.INFO)` |

`monkeypatch.setenv("PATH", ...)` and `monkeypatch.delenv("TOKEN", raising=False)` are how a
test controls the environment a script reads, without leaking it into the next test.

### Parametrize

One test function, many cases, each reported separately:

```python
@pytest.mark.parametrize(
    ("name", "valid"),
    [
        ("orders-20261201T020000Z.dump", True),
        ("orders-20261201T020000Z.dump.tmp", False),
        ("orders-20261301T020000Z.dump", False),     # month 13
        ("Orders-20261201T020000Z.dump", False),
    ],
    ids=["ok", "trailing-text", "bad-date", "upper-case"],
)
def test_parse_name(name, valid):
    assert (parse_name(name) is not None) is valid
```

Parametrize **boundaries**, not just typical values: exactly at the limit, one over, zero,
empty, the day a week or month changes, the last day of a year. Most of the bugs worth catching
live there. Stacking two `parametrize` decorators runs the cross product. `pytest.param(...,
marks=pytest.mark.xfail)` marks a single case.

### Markers

`@pytest.mark.skip(reason=...)`, `@pytest.mark.skipif(sys.platform == "darwin", reason=...)`,
`@pytest.mark.xfail(reason=...)` (expected to fail; with `xfail_strict = true` an unexpected
pass is a failure, so fixed bugs don't hide). Custom markers (`@pytest.mark.slow`,
`@pytest.mark.cluster`) let CI choose: `pytest -m "not slow"`. Register them in `markers =` and
turn on `--strict-markers` so a typo in a marker name is an error, not a silently unselected
test.

### Replacing things at the right boundary

A test that runs your backup pruner for real would delete real backups. So you replace the
outside world. **Where** you cut it decides what the test proves:

- **Too deep**: patching your own helper (`retention.delete`) proves only that `main` calls a
  function. If `delete` builds the wrong command, the test passes.
- **Too shallow**: no fake at all, and the test needs a cloud bucket and credentials.
- **About right**: the process boundary. Put a fake `gcloud` executable first on `PATH` (with
  `monkeypatch.setenv`) that records its arguments and prints canned output, or replace
  `subprocess.run` and check the exact argument list. Either way your real command-building
  code runs, and the test checks the command that would hit the cloud.

```python
import json
import os
import stat
import sys


@pytest.fixture
def fake_gcloud(tmp_path, monkeypatch):
    log = tmp_path / "calls.jsonl"
    exe = tmp_path / "bin" / "gcloud"
    exe.parent.mkdir()
    exe.write_text(
        f"#!{sys.executable}\n"
        "import json, os, sys\n"
        f"open({str(log)!r}, 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n"
        "sys.stdout.write(os.environ.get('FAKE_LS', ''))\n"
    )
    exe.chmod(exe.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("PATH", f"{exe.parent}{os.pathsep}{os.environ['PATH']}")
    return lambda: [json.loads(l) for l in log.read_text().splitlines()] if log.exists() else []
```

`sys.executable` in the shebang makes the fake run with the same interpreter as the tests,
whatever the machine. The same thinking applies to HTTP: start a tiny `http.server` on
`127.0.0.1` port `0` (the OS picks a free port) in a fixture and point the code at it, or patch
`urllib.request.urlopen` / use `httpx.MockTransport` / the `respx` or `responses` libraries.
For a "service is down" test, use a port nothing listens on.

**`unittest.mock`** is the general tool when you do patch objects:

```python
from unittest import mock


def test_rm_failure_is_exit_1(monkeypatch):
    def fake_run(cmd, **kw):
        if cmd[:3] == ["gcloud", "storage", "rm"]:
            raise subprocess.CalledProcessError(1, cmd, stderr="503")
        return subprocess.CompletedProcess(cmd, 0, stdout=LISTING, stderr="")
    monkeypatch.setattr(subprocess, "run", fake_run)
    ...

with mock.patch("retention.urllib.request.urlopen", autospec=True) as urlopen:
    ...
    req = urlopen.call_args.args[0]
    assert req.get_header("Content-type") == "application/json"
```

- **Patch where the name is looked up**, not where it's defined. If the module did `from
  subprocess import run`, patching `subprocess.run` does nothing to it; you'd patch
  `retention.run`. Code that does `import subprocess` and calls `subprocess.run` is patched
  through `subprocess.run`.
- **`autospec=True`** makes the mock enforce the real signature, so a renamed parameter or a
  typo'd method fails the test instead of passing silently.
- **`side_effect`** makes a mock raise or compute its result; **`return_value`** fixes it.
  `assert_called_once_with(...)` checks the interaction.
- **The cost of mocks**: a test full of "was this method called with these arguments" checks
  the *implementation*. A harmless refactor breaks it, and a real behaviour bug can pass it.
  Prefer checking outcomes (the command that would run, the output, the exit code, the file on
  disk) and mock only what you can't run.

### Testing a CLI end to end

Two levels, both useful:

```python
def test_dry_run_prints_plan(fake_gcloud, capsys, monkeypatch):
    monkeypatch.setenv("FAKE_LS", "gs://b/orders-20261201T020000Z.dump\n")
    assert retention.main(["--bucket", "b", "--dry-run", "--now", "2026-12-10T00:00:00Z"]) == 0
    out = json.loads(capsys.readouterr().out)
    assert out["dry_run"] is True
    assert not [c for c in fake_gcloud() if c[:2] == ["storage", "rm"]]


def test_script_runs_as_a_program(tmp_path):
    p = subprocess.run([sys.executable, "retention.py", "--help"],
                       capture_output=True, text=True, timeout=30)
    assert p.returncode == 0 and "--keep-daily" in p.stdout
```

In-process (`main(argv)` plus `capsys`) is fast, shows real tracebacks, and works with
`monkeypatch`. A subprocess run proves the file actually starts as a program (the `__main__`
guard, the shebang, imports), but patches don't reach into it. Use `sys.executable`, not
`"python"`, so it's the same interpreter. `argparse` errors arrive in-process as `SystemExit`:
`with pytest.raises(SystemExit) as e: ...; assert e.value.code == 2`.

### Coverage, and what it doesn't tell you

`pytest --cov=retention --cov-report=term-missing` (from `pytest-cov`) prints the percentage of
lines executed and the line numbers that weren't. Add `--cov-branch` to count both sides of
every `if`.

- **Low coverage is a fact**: those lines never ran in a test, so nothing checks them.
- **High coverage is not**: a test that calls `plan()` and asserts nothing covers every line
  of it and catches nothing. Coverage measures what ran, not what was checked.
- **Mutation testing** measures what was checked: change the code in small ways (`<` to `<=`,
  drop a `not`, return early) and see whether any test fails. A change no test notices is a
  bug your suite would let through. `mutmut` and `cosmic-ray` automate it for Python. This
  lesson's challenge does it for you, with mutants chosen to match real failures.

### pytest in CI

Run the suite in a fresh environment with pinned dependencies, the same way every time:
`python -m venv .venv && .venv/bin/pip install -r requirements-dev.txt && .venv/bin/python -m
pytest`. `tox` and `nox` run it across several Python versions from one config. Keep the fast
tests the default and mark the slow or cluster-dependent ones, so a pull request gets an answer
in a minute. [l06](../l06-shipping-python-tools/) puts pytest, ruff and mypy into one CI
gate.

## Try it

Uses the challenge's `.venv/`: run the [challenge](challenge/)'s `./setup.sh` first, then
start from the `challenge/` directory.

```bash
VENV=$PWD/.venv
mkdir -p /tmp/m20-l05/tests && cd /tmp/m20-l05
cat > freeze.py <<'EOF'
from datetime import date


def in_freeze(d: date) -> bool:
    """Change freeze: Dec 20 to Jan 2 inclusive."""
    return (d.month == 12 and d.day >= 20) or (d.month == 1 and d.day < 2)
EOF
cat > tests/test_freeze.py <<'EOF'
from datetime import date

import pytest

from freeze import in_freeze


@pytest.mark.parametrize(("d", "want"), [
    (date(2026, 12, 19), False),
    (date(2026, 12, 20), True),
    (date(2026, 12, 31), True),
    (date(2027, 1, 1), True),
    (date(2027, 1, 2), True),
    (date(2027, 1, 3), False),
])
def test_in_freeze(d, want):
    assert in_freeze(d) is want
EOF
printf '[tool.pytest.ini_options]\npythonpath = ["."]\n' > pyproject.toml
$VENV/bin/python -m pytest -q --cov=freeze --cov-report=term-missing
```

Five of six cases pass and `test_in_freeze[d4-True]` fails: `assert False is True`, for
January 2. Coverage says 100%. The boundary test found an off-by-one that full coverage didn't.
Change `< 2` to `<= 2`, run again, then `cd / && rm -rf /tmp/m20-l05`.

## Common mistakes

- **Assertion-free tests**: they run code and check nothing; coverage goes up, safety doesn't.
- **Mocking your own functions**: the test proves the wiring, not the behaviour.
- **Patching the wrong name**: patching `subprocess.run` when the module did `from subprocess
  import run`; the real one runs.
- **Mocks without `autospec`**: a renamed method or wrong arguments still pass.
- **Shared mutable fixtures** with a wide scope: order-dependent failures.
- **Real side effects**: tests that call the real `gcloud`, `kubectl` or an HTTP API, and then
  pass or fail depending on someone's credentials.
- **Naive datetimes** in tests of code that uses UTC: comparisons raise `TypeError: can't
  compare offset-naive and offset-aware datetimes`, or worse, pass in one timezone and fail in
  another.
- **Testing only the happy path**: the failure paths (command fails, server down, bad input)
  are where scripts do damage.
- **`print` debugging and wondering where the output went**: pytest captures it; use `-s`, or
  look in the failure report.

## Check yourself

1. A fixture raises during setup. How does pytest report the test, and why is that useful?
2. You have a session-scoped fixture that creates a fake API server. Tests change its data and
   start failing only when run together. What's the fix?
3. Your module does `from subprocess import run`. Which name do you patch, and why?
4. Why is a fake `gcloud` on `PATH` usually a better boundary than patching your own
   `delete()` helper?
5. Your suite has 100% line coverage and a mutation tool reports that changing `>` to `>=` in
   the retention window survives. What does that tell you, and what test is missing?
6. When is a subprocess-based CLI test worth its cost over calling `main(argv)` in-process?

<details>
<summary>Answers</summary>

1. As `ERROR`, not `FAILED`. It tells you the problem is in the setup, not in the code the test
   checks.
2. Layer it: keep the server session-scoped, and add a function-scoped fixture that resets its
   data before each test (and hands the server to the test).
3. `yourmodule.run`: the name was copied into your module's namespace at import time, so
   patching `subprocess.run` doesn't change what `yourmodule.run` refers to.
4. Your real command-building code still runs, so the test checks the exact command that
   would hit the cloud (the URLs, the flags). Patching `delete()` skips the very code most
   likely to be wrong.
5. Every line runs, but no test distinguishes "exactly at the boundary" from "just inside it".
   Add a parametrized test with a value exactly on the boundary (and one each side).
6. When what you need to prove is that the file works as a program: the `__main__` guard,
   the shebang and interpreter, import-time behaviour, real exit codes and signals. For logic
   and argument handling, in-process is faster and patchable.

</details>

## Further reading

- *Python Testing with pytest*, 2nd ed. (Brian Okken): ch. 2, "Writing Test Functions";
  ch. 3, "pytest Fixtures"; ch. 4, "Builtin Fixtures"; ch. 5, "Parametrization"; ch. 6,
  "Markers"; ch. 7, "Strategy"; ch. 9, "Coverage"; ch. 10, "Mocking"; ch. 12, "Testing
  Scripts and Applications".
- *Python for DevOps* (Gift, Behrman, Deza, Gheorghiu): ch. 8, "Pytest for DevOps"
  (fixtures, `conftest.py`, and testing infrastructure).
- [pytest documentation](https://docs.pytest.org/) (how-to guides for fixtures, monkeypatch,
  parametrize and capture); [unittest.mock](https://docs.python.org/3/library/unittest.mock.html)
  (especially "Where to patch" and autospeccing).
- [pytest-cov](https://pytest-cov.readthedocs.io/) and [coverage.py](https://coverage.readthedocs.io/);
  [mutmut](https://mutmut.readthedocs.io/).
