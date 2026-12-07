"""Test-case generator for r7-log-stats-script.

Builds inputs only: one git repo per case, made with `git fast-import` so a
20,000-commit history takes a second or two. verify.sh holds the sha256 of the
expected output for each case, never the output. `python3 gen.py sample <dir>`
builds the practice repo that setup.sh makes.
"""
import os
import random
import shutil
import subprocess
import sys

ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
ENV.update({"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "LC_ALL": "C", "TZ": "UTC"})


class History:
    """A main line plus short-lived side branches, emitted as a fast-import stream."""

    def __init__(self, start=1793520000):
        self.out = []
        self.mark = 0
        self.ts = start
        self.files = {}        # path -> bytes, the state of main
        self.head = None

    def _data(self, payload):
        self.out.append(b"data %d\n" % len(payload) + payload + b"\n")

    def commit(self, author, msg, changes, ref="refs/heads/main", parent=None, merge=None):
        """changes: {path: bytes or None (delete)}"""
        self.mark += 1
        self.ts += 600
        ident = author.encode() + b" %d +0000" % self.ts
        self.out.append(b"commit %s\nmark :%d\nauthor %s\ncommitter %s\n" % (
            ref.encode(), self.mark, ident, ident))
        self._data(msg.encode())
        if parent:
            self.out.append(b"from :%d\n" % parent)
        if merge:
            self.out.append(b"merge :%d\n" % merge)
        for path, content in sorted(changes.items()):
            p = quote(path)
            if content is None:
                self.out.append(b"D %s\n" % p)
            else:
                self.out.append(b"M 100644 inline %s\n" % p)
                self._data(content)
        return self.mark

    def main(self, author, msg, changes):
        m = self.commit(author, msg, changes, parent=self.head)
        self.head = m
        for p, c in changes.items():
            if c is None:
                self.files.pop(p, None)
            else:
                self.files[p] = c
        return m

    def side_and_merge(self, branch, commits, merger, msg):
        """commits: list of (author, msg, changes) on a branch off main, then a --no-ff merge."""
        ref = "refs/heads/" + branch
        tip, state = self.head, dict(self.files)
        for author, cmsg, changes in commits:
            tip = self.commit(author, cmsg, changes, ref=ref, parent=tip)
            for p, c in changes.items():
                if c is None:
                    state.pop(p, None)
                else:
                    state[p] = c
        diff = {p: c for p, c in state.items() if self.files.get(p) != c}
        diff.update({p: None for p in self.files if p not in state})
        self.head = self.commit(merger, msg, diff, parent=self.head, merge=tip)
        self.files = state
        self.out.append(b"reset %s\nfrom 0000000000000000000000000000000000000000\n\n" % ref.encode())

    def build(self, path, mailmap=None):
        shutil.rmtree(path, ignore_errors=True)
        os.makedirs(path)
        run = lambda *a, **kw: subprocess.run(["git", "-C", path] + list(a), env=ENV, check=True,
                                              capture_output=True, **kw)
        run("init", "-q", "-b", "main")
        if mailmap:
            self.main("Repo Bot <bot@example.com>", "Add .mailmap", {".mailmap": mailmap.encode()})
        run("fast-import", "--quiet", input=b"".join(self.out))
        run("reset", "-q", "--hard", "main")
        run("gc", "-q", "--auto")
        return path


def quote(path):
    if any(c in path for c in '"\n\\') or path.startswith('"'):
        return b'"' + path.encode().replace(b"\\", b"\\\\").replace(b'"', b'\\"') + b'"'
    return path.encode()


def lines(rng, n, tag):
    return "".join("%s %d %d\n" % (tag, k, rng.randint(0, 999)) for k in range(n)).encode()


PEOPLE = ["Dana Kim <dana.kim@example.com>", "Sam Ortiz <sam.ortiz@example.com>",
          "Priya Nair <priya.nair@example.com>", "Leo Brandt <leo.brandt@example.com>",
          "Mei Chen <mei.chen@example.com>"]


def sample(path):
    rng = random.Random(7)
    h = History()
    h.main(PEOPLE[0], "Initial import", {"app/main.py": lines(rng, 12, "main"),
                                         "README.md": b"# app\n", "assets/logo.png": b"\x89PNG\x00\x01\x02"})
    for i in range(24):
        p = rng.choice(["app/main.py", "app/util.py", "docs/guide.md", "README.md"])
        h.main(rng.choice(PEOPLE), "change %d" % i, {p: lines(rng, rng.randint(2, 15), "v%d" % i)})
        if i == 10:
            h.side_and_merge("feat", [(PEOPLE[1], "feat: part 1", {"app/feat.py": lines(rng, 8, "f")}),
                                      (PEOPLE[1], "feat: part 2", {"app/feat.py": lines(rng, 9, "g")})],
                             PEOPLE[4], "Merge branch 'feat'")
        if i == 15:
            h.main(PEOPLE[2], "assets: new logo", {"assets/logo.png": b"\x89PNG\x00\x07\x08\x09"})
        if i == 18:
            h.main(PEOPLE[3], "docs: rename guide", {"docs/guide.md": None,
                                                    "docs/user-guide.md": h.files.get("docs/guide.md", b"x\n")})
    return h.build(path)


def single(path):
    h = History()
    h.main(PEOPLE[2], "Only commit", {"one.txt": b"a\nb\nc\n"})
    return h.build(path)


def awkward(path):
    """Delimiter-hostile metadata: pipes, tabs, commas, percent signs, multi-line bodies."""
    rng = random.Random(11)
    h = History()
    odd = ["José Núñez, Jr. <jose@example.com>", "O'Brien | Ops <ob@example.com>",
           "Zoë Tab\tStop <zoe@example.com>", PEOPLE[0]]
    h.main(odd[0], "init | with pipes, commas\tand tabs", {"data/a b.txt": b"1\n"})
    for i in range(40):
        msg = rng.choice(["fix: 100% of the | cases", "chore,with,commas", "subject\n\nbody line 1\nbody | line 2\n\n1\t2\t3",
                          "--format=%H looks like a flag", "trailing spaces   "])
        p = rng.choice(["data/a b.txt", "data/c,d.txt", "src/x|y.py", "src/plain.py"])
        h.main(odd[i % len(odd)], msg, {p: lines(rng, rng.randint(1, 9), "w%d" % i)})
    return h.build(path)


def unicode_paths(path):
    rng = random.Random(13)
    h = History()
    h.main(PEOPLE[4], "menu", {"café/menü.txt": b"soup\n", "naïve.md": b"x\n", "plain.txt": b"p\n"})
    for i in range(30):
        p = rng.choice(["café/menü.txt", "naïve.md", "plain.txt", "日本/設定.yaml"])
        h.main(rng.choice(PEOPLE), "edit %d" % i, {p: lines(rng, rng.randint(1, 12), "u%d" % i)})
    return h.build(path)


def mailmapped(path):
    rng = random.Random(17)
    h = History()
    alias = ["dkim <dkim@laptop.local>", "Dana K <dana@old.example.com>"]
    who = PEOPLE + alias
    h.main(PEOPLE[1], "start", {"f.txt": b"0\n"})
    for i in range(60):
        h.main(who[i % len(who)], "c%d" % i, {"f%d.txt" % (i % 7): lines(rng, rng.randint(1, 5), "m%d" % i)})
    mm = ("Dana Kim <dana.kim@example.com> dkim <dkim@laptop.local>\n"
          "Dana Kim <dana.kim@example.com> <dana@old.example.com>\n")
    h.main(PEOPLE[1], "Add .mailmap", {".mailmap": mm.encode()})
    return h.build(path)


def ties(path):
    """Equal counts and equal churn, so the tie-break order decides the output."""
    h = History()
    for i, a in enumerate(["Bea <b@example.com>", "Al <a@example.com>", "al <al@example.com>",
                           "Bea <b@example.com>", "Al <a@example.com>", "al <al@example.com>"]):
        h.main(a, "t%d" % i, {"z%d.txt" % i: b"1\n2\n", "B%d.txt" % i: b"1\n2\n", "b%d.txt" % i: b"x\ny\n"})
    return h.build(path)


def merges_heavy(path):
    rng = random.Random(19)
    h = History()
    h.main(PEOPLE[0], "init", {"core.py": lines(rng, 5, "c")})
    for i in range(25):
        h.side_and_merge("pr-%d" % i, [(rng.choice(PEOPLE), "pr %d.%d" % (i, k),
                                        {rng.choice(["core.py", "api.py", "db.py"]): lines(rng, rng.randint(2, 8), "p%d%d" % (i, k))})
                                       for k in range(rng.randint(1, 3))],
                         PEOPLE[4], "Merge pull request #%d" % i)
        if i % 4 == 0:
            h.main(PEOPLE[3], "hotfix %d" % i, {"core.py": lines(rng, 6, "h%d" % i)})
    return h.build(path)


def big(path):
    rng = random.Random(23)
    h = History()
    paths = ["svc%d/mod%d.py" % (a, b) for a in range(20) for b in range(15)]
    h.main(PEOPLE[0], "init", {p: lines(rng, 6, "i") for p in paths[:50]})
    people = PEOPLE + ["Dev %02d <dev%02d@example.com>" % (k, k) for k in range(40)]
    for i in range(20000):
        if i % 500 == 250:
            h.side_and_merge("b%d" % i, [(rng.choice(people), "side %d" % i,
                                          {rng.choice(paths): lines(rng, rng.randint(1, 8), "s%d" % i)})],
                             PEOPLE[4], "Merge %d" % i)
            continue
        ch = {rng.choice(paths): lines(rng, rng.randint(1, 8), "b%d" % i) for _ in range(rng.randint(1, 3))}
        h.main(rng.choice(people), "commit %d" % i, ch)
    return h.build(path)


CASES = [
    ("sample", "practice repo: a merge, a binary file, a rename", sample),
    ("single", "one commit", single),
    ("awkward", "pipes, tabs, commas and % in names, subjects and paths", awkward),
    ("unicode", "non-ASCII paths", unicode_paths),
    ("mailmap", "one person, three identities, a .mailmap", mailmapped),
    ("ties", "equal counts and equal churn", ties),
    ("merges", "25 merged pull requests", merges_heavy),
    ("big", "20,000 commits, 10-second limit", big),
]


def cases(workdir):
    out = []
    for name, desc, fn in CASES:
        repo = fn(os.path.join(workdir, "repos", name))
        out.append({"name": name, "desc": desc, "args": [repo]})
    return out


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "sample":
        sample(sys.argv[2])
        print(sys.argv[2])
    else:
        sys.exit("usage: gen.py sample <dir>")
