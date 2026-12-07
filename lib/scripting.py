#!/usr/bin/env python3
"""Grader for the scripting/ exercises (HackerRank-style coding tasks).

Each scripting exercise directory holds:
    gen.py      cases(workdir) -> list of test cases (inputs only, never answers)
    solve.py    the learner's program (or solve.sh, which wins if it exists)
    verify.sh   pipes "<case-name> <sha256-of-expected-output>" lines into this

For every case this runs the learner's program with the case's arguments and
stdin, normalises the output (CRLF -> LF, trailing newlines collapsed to one),
and compares its sha256 with the expected hash. Expected OUTPUT never appears
anywhere in the repo, only its hash, so the grader can't be read for answers.

Inputs are kept under <exercise>/.verify-last/<case>/ after a run, next to
what the program printed, so a failing case can be debugged by hand.

Optional per-case keys, for the shell exercises where the exit code and side
effects are part of the contract:
    "exit_code": True   the program may exit non-zero; "exit=<code>" is appended
                        to its output before hashing, so the code is graded too
    "post": callable    called after the run; the bytes it returns are appended
                        to the output before hashing (e.g. a directory listing)

EXIT CODES follow the repo contract: 0 all cases pass, 1 any case fails,
2 not runnable (stub not written, gen.py broken, hash list malformed).

    verify.sh:  python3 lib/scripting.py <exercise-dir> <<'EOF' ... EOF
    authoring:  python3 lib/scripting.py <exercise-dir> --print-hashes [--program PATH]
"""
import hashlib
import importlib.util
import os
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True  # keep __pycache__ out of the exercise dirs
sys.stdout.reconfigure(line_buffering=True)  # keep per-case lines ahead of the stderr summary

STUB_MARKER = "DRILL-STUB"
TIMEOUT = 10

if sys.stdout.isatty() and not os.environ.get("NO_COLOR"):
    RED, GRN, YEL, DIM, OFF = "\033[31m", "\033[32m", "\033[33m", "\033[2m", "\033[0m"
else:
    RED = GRN = YEL = DIM = OFF = ""


def unrunnable(msg):
    print(f"{YEL}NOT RUNNABLE{OFF}: {msg}", file=sys.stderr)
    sys.exit(2)


def normalise(raw):
    text = raw.replace(b"\r\n", b"\n").rstrip(b"\n")
    return text + b"\n" if text else b""


def find_program(exdir, override=None):
    if override:
        path = os.path.abspath(override)
    else:
        sh, py = os.path.join(exdir, "solve.sh"), os.path.join(exdir, "solve.py")
        path = sh if os.path.exists(sh) else py
    if not os.path.exists(path):
        unrunnable(f"no solve.py or solve.sh in {exdir}.")
    with open(path, encoding="utf-8", errors="replace") as fh:
        if STUB_MARKER in fh.read():
            unrunnable(f"{os.path.basename(path)} is still the stub. Write your solution "
                       f"(and delete the {STUB_MARKER} line) first.")
    if path.endswith(".sh"):
        return ["bash", path]
    return [sys.executable, path]


def load_cases(exdir, workdir):
    spec = importlib.util.spec_from_file_location("drill_gen", os.path.join(exdir, "gen.py"))
    mod = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(mod)
        return mod.cases(workdir)
    except Exception as exc:  # a broken generator is a broken drill, not a failed attempt
        unrunnable(f"gen.py could not build the test cases: {exc!r}")


def run(cmd, case, cwd):
    try:
        proc = subprocess.run(cmd + list(case["args"]), input=case.get("stdin", b""),
                              capture_output=True, timeout=TIMEOUT, cwd=cwd)
        return proc.returncode, proc.stdout, proc.stderr, False
    except subprocess.TimeoutExpired as exc:
        return None, exc.stdout or b"", exc.stderr or b"", True


def main():
    args = sys.argv[1:]
    if not args:
        unrunnable("usage: scripting.py <exercise-dir> [--print-hashes] [--program PATH]")
    exdir = os.path.abspath(args[0])
    print_hashes = "--print-hashes" in args
    override = args[args.index("--program") + 1] if "--program" in args else None

    expected = {}
    if not print_hashes:
        for line in sys.stdin.read().splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if len(parts) != 2 or len(parts[1]) != 64:
                unrunnable(f"malformed hash line in verify.sh: {line!r}")
            expected[parts[0]] = parts[1]
        if not expected:
            unrunnable("verify.sh passed no expected hashes.")

    cmd = find_program(exdir, override)
    last = os.path.join(exdir, ".verify-last")
    shutil.rmtree(last, ignore_errors=True)
    os.makedirs(last)
    cases = load_cases(exdir, last)

    if not print_hashes:
        names = {c["name"] for c in cases}
        if names != set(expected):
            unrunnable("gen.py and verify.sh disagree on the test cases "
                       f"(missing hashes: {sorted(names - set(expected))}, "
                       f"unknown hashes: {sorted(set(expected) - names)}).")

    failed = 0
    for case in cases:
        cdir = os.path.join(last, case["name"])
        os.makedirs(cdir, exist_ok=True)
        with open(os.path.join(cdir, "args"), "w") as fh:
            fh.write(" ".join(case["args"]) + "\n")
        if case.get("stdin") is not None:
            with open(os.path.join(cdir, "stdin"), "wb") as fh:
                fh.write(case["stdin"])
        code, out, err, timed_out = run(cmd, case, cdir)
        if case.get("exit_code") and not timed_out:
            out = normalise(out) + b"exit=%d\n" % code
        if case.get("post") and not timed_out:
            out = normalise(out) + case["post"]()
        with open(os.path.join(cdir, "your-output"), "wb") as fh:
            fh.write(out)
        with open(os.path.join(cdir, "your-stderr"), "wb") as fh:
            fh.write(err)
        digest = hashlib.sha256(normalise(out)).hexdigest()
        if print_hashes:
            print(f"{case['name']} {digest}")
            continue
        why = None
        if timed_out:
            why = f"timed out after {TIMEOUT}s"
        elif code != 0 and not case.get("exit_code"):
            tail = err.decode(errors="replace").strip().splitlines()[-1:] or [""]
            why = f"exited {code}: {tail[0][:200]}"
        elif digest != expected[case["name"]]:
            why = "wrong output"
        if why:
            failed += 1
            print(f"  {RED}FAIL{OFF}  {case['name']:<22} {case['desc']}  ({why})")
        else:
            print(f"  {GRN}ok{OFF}    {case['name']:<22} {case['desc']}")

    if print_hashes:
        return 0
    total = len(cases)
    print()
    if failed:
        rel = os.path.relpath(last)
        print(f"{RED}FAIL{OFF}: {failed} of {total} hidden cases wrong. Each case's args, input and "
              f"your output are in {rel}/<case>/.", file=sys.stderr)
        return 1
    print(f"{GRN}PASS{OFF} - all {total} hidden cases match.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
