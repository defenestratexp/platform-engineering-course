#!/usr/bin/env python3
"""Helpers for the git/ drills: build a throwaway repo with a scripted history, and
grade answers without storing them.

Building. Every commit gets a fixed author, committer and date, and git runs with the
user's global and system config switched off (no hooks, no signing, no templates), so
the same script builds byte-identical history, the same commit hashes, on any host.

    from gitrepo import Repo
    r = Repo("/path/work/shop", start="2026-10-01 09:00")
    r.write("app.py", "print('hi')\\n")
    r.commit("app: first", author="Dana Kim <dana@example.com>")   # -> full hash
    r.tick(hours=5)                                               # move the clock

Grading. verify.sh holds only sha256 hashes of the normalised expected answers, never
the answers. Commit answers are resolved in the drill repo first, so a short hash is
as good as the full one.

    python3 lib/gitrepo.py check-answers <answers.txt> <repo> <<'EOF'
    <key> <kind> <sha256>        kind: text | int | commit
    EOF

Exit codes follow the repo contract: 0 all answers right, 1 any wrong or missing,
2 not runnable.
"""
import hashlib
import os
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone

sys.dont_write_bytecode = True

CLEAN_ENV = {
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_TERMINAL_PROMPT": "0",
    "LC_ALL": "C",
    "TZ": "UTC",
}


def git_env(extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(CLEAN_ENV)
    if extra:
        env.update(extra)
    return env


class Repo:
    def __init__(self, path, start="2026-10-01 09:00", bare=False, init=True):
        self.path = os.path.abspath(path)
        self.when = datetime.strptime(start, "%Y-%m-%d %H:%M").replace(tzinfo=timezone.utc)
        if init:
            shutil.rmtree(self.path, ignore_errors=True)
            os.makedirs(self.path)
            args = ["init", "-q", "-b", "main"] + (["--bare"] if bare else [])
            self.git(*args)
            self.git("config", "user.name", "Drill Setup")
            self.git("config", "user.email", "setup@example.com")
            self.git("config", "gc.auto", "0")
            self.git("config", "core.quotePath", "true")

    # ------------------------------------------------------------------ git ----
    def git(self, *args, author=None, input=None, check=True):
        a_name, a_mail = split_ident(author or "Drill Setup <setup@example.com>")
        stamp = "@%d +0000" % int(self.when.timestamp())
        env = git_env({
            "GIT_AUTHOR_NAME": a_name, "GIT_AUTHOR_EMAIL": a_mail, "GIT_AUTHOR_DATE": stamp,
            "GIT_COMMITTER_NAME": a_name, "GIT_COMMITTER_EMAIL": a_mail,
            "GIT_COMMITTER_DATE": stamp,
        })
        p = subprocess.run(["git", "-C", self.path] + list(args), env=env, input=input,
                           capture_output=True, text=True)
        if check and p.returncode != 0:
            raise RuntimeError("git %s failed: %s" % (" ".join(args), p.stderr.strip()))
        return p.stdout.strip()

    # ---------------------------------------------------------------- files ----
    def write(self, rel, content, executable=False):
        full = os.path.join(self.path, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as fh:
            fh.write(content)
        if executable:
            os.chmod(full, 0o755)

    def append(self, rel, content):
        self.write(rel, self.read(rel) + content)

    def read(self, rel):
        with open(os.path.join(self.path, rel), encoding="utf-8") as fh:
            return fh.read()

    def replace(self, rel, old, new, count=1):
        text = self.read(rel)
        if old not in text:
            raise RuntimeError("%r not found in %s" % (old, rel))
        self.write(rel, text.replace(old, new, count))

    def rm(self, rel):
        os.remove(os.path.join(self.path, rel))

    # -------------------------------------------------------------- commits ----
    def tick(self, hours=0, minutes=0, days=0):
        self.when += timedelta(days=days, hours=hours, minutes=minutes)

    def set_time(self, stamp):
        self.when = datetime.strptime(stamp, "%Y-%m-%d %H:%M").replace(tzinfo=timezone.utc)

    def commit(self, msg, author=None, tick_minutes=37):
        self.tick(minutes=tick_minutes)
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-F", "-", author=author, input=msg + "\n")
        return self.head()

    def merge(self, branch, msg, author=None, tick_minutes=37):
        self.tick(minutes=tick_minutes)
        self.git("merge", "-q", "--no-ff", "-m", msg, branch, author=author)
        return self.head()

    def head(self):
        return self.git("rev-parse", "HEAD")


def split_ident(ident):
    name, _, rest = ident.partition("<")
    return name.strip(), rest.rstrip(">").strip()


# ------------------------------------------------------------------ grading ----
def norm(kind, value, repo):
    value = value.strip()
    if kind == "int":
        return str(int(value))
    if kind == "commit":
        p = subprocess.run(["git", "-C", repo, "rev-parse", "--verify", "-q", value + "^{commit}"],
                           env=git_env(), capture_output=True, text=True)
        if p.returncode != 0 or len(value) < 7:
            raise ValueError("%r is not a commit in the drill repo (use at least 7 hex digits)" % value)
        return p.stdout.strip()
    return " ".join(value.split()).lower()


def read_answers(path):
    answers = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            if line.lstrip().startswith("#") or ":" not in line:
                continue
            key, _, value = line.partition(":")
            answers[key.strip()] = value.strip()
    return answers


def check_answers(answers_file, repo):
    expected = []
    for line in sys.stdin.read().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) != 3 or len(parts[2]) != 64:
            print("NOT RUNNABLE: malformed hash line %r" % line, file=sys.stderr)
            return 2
        expected.append(parts)
    if not os.path.isdir(repo):
        print("NOT RUNNABLE: %s is missing - run ./setup.sh." % repo, file=sys.stderr)
        return 2
    if not os.path.isfile(answers_file):
        print("FAIL: no %s yet." % answers_file, file=sys.stderr)
        return 1
    given = read_answers(answers_file)
    wrong = 0
    for key, kind, digest in expected:
        value = given.get(key, "")
        if not value:
            print("  FAIL  %-18s no answer" % key)
            wrong += 1
            continue
        try:
            got = hashlib.sha256(norm(kind, value, repo).encode()).hexdigest()
        except ValueError as exc:
            print("  FAIL  %-18s %s" % (key, exc))
            wrong += 1
            continue
        if got == digest:
            print("  ok    %-18s %s" % (key, value))
        else:
            print("  FAIL  %-18s %s is not it" % (key, value))
            wrong += 1
    return 1 if wrong else 0


def print_hash(kind, value, repo):
    print(hashlib.sha256(norm(kind, value, repo).encode()).hexdigest())


if __name__ == "__main__":
    if len(sys.argv) >= 4 and sys.argv[1] == "check-answers":
        sys.exit(check_answers(sys.argv[2], sys.argv[3]))
    if len(sys.argv) == 5 and sys.argv[1] == "hash":   # authoring: hash <kind> <value> <repo>
        print_hash(sys.argv[2], sys.argv[3], sys.argv[4])
        sys.exit(0)
    print(__doc__, file=sys.stderr)
    sys.exit(2)
