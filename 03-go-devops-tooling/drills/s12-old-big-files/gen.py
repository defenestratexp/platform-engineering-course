"""Test-case generator for s12-old-big-files.

Builds directory trees under the verify workdir, with sparse files (so "big"
costs no disk) and mtimes set relative to now, never within hours of a
boundary. verify.sh holds the sha256 of the expected output plus exit code for
each case, never the output itself. `python3 gen.py sample <dir>` builds the
practice tree that setup.sh creates.
"""
import os
import random
import shutil
import sys
import time

DAY = 86400
MIB = 1024 * 1024


def mk(root, rel, size, age_days):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as fh:
        fh.truncate(size)  # sparse: apparent size only
    t = time.time() - age_days * DAY
    os.utime(path, (t, t))
    return path


def tree(root, files, extra=None):
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(root)
    for rel, size, age in files:
        mk(root, rel, size, age)
    if extra:
        extra(root)
    return root


SAMPLE = [
    ("app/logs/app.log", 3 * MIB, 0.2),
    ("app/logs/app.log.1", 40 * MIB, 3.5),
    ("app/logs/app.log.2.gz", 9 * MIB, 9.5),
    ("app/logs/access log 2026-10.txt", 120 * MIB, 40.5),
    ("app/cache/blob-001", 2 * MIB, 12.5),
    ("app/cache/blob-002", 512 * 1024, 30.5),
    ("db/dumps/orders-2026-09-01.sql", 800 * MIB, 84.5),
    ("db/dumps/orders-2026-11-23.sql", 820 * MIB, 1.2),
    ("home/dev/.cache/pip/wheel.whl", 15 * MIB, 60.5),
    ("tmp/core.12345", 1536 * MIB, 6.5),
]


def edge_extra(root):
    # symlinks are not regular files: neither the link nor what it points at via the link
    os.symlink("../db/dumps/orders-2026-09-01.sql", os.path.join(root, "links", "dump-link"))
    os.symlink("../db", os.path.join(root, "links", "db-dir-link"))
    # an old, empty directory is not a file
    os.makedirs(os.path.join(root, "old-empty-dir"))
    t = time.time() - 90 * DAY
    os.utime(os.path.join(root, "old-empty-dir"), (t, t))


def edge(root):
    files = [
        ("plain", 2048, 10.5),
        ("with space.log", 2048, 10.5),
        ("  leading spaces", 2048, 10.5),
        ("-rf", 4096, 10.5),
        ("--help", 4096, 10.5),
        ("*", 1024, 10.5),
        ("$(touch pwned)", 1024, 10.5),
        ("back\\slash", 1024, 10.5),
        ("tab\there", 1024, 10.5),
        ("café.bin", 1024, 10.5),
        (".hidden/.also-hidden", 8192, 10.5),
        ("a/b/c/d/e/deep.dat", 1023, 10.5),          # one byte under: out
        ("a/b/c/d/e/exact.dat", 1024, 10.5),         # exactly the minimum: in
        ("day-and-a-half.log", 5000, 1.5),           # older than 1 day: in (find -mtime +1 says no)
        ("most-of-a-day.log", 5000, 0.8),            # out
        ("links/real.txt", 50, 50.5),                # too small
    ]
    os.makedirs(root, exist_ok=True)
    return tree(root, files, edge_extra)


def random_tree(root, seed, n):
    rng = random.Random(seed)
    files = []
    for i in range(n):
        d = "/".join(rng.choice(["var", "srv", "data", "logs", "x y", "2026"]) for _ in range(rng.randint(0, 3)))
        name = "%s-%05d%s" % (rng.choice(["log", "dump", "core", "tmp file", ".swp"]), i,
                              rng.choice([".gz", ".log", "", ".bin"]))
        size = rng.choice([0, 1, 1023, 1024, 4096, 99999, MIB - 1, MIB, MIB + 1, 7 * MIB, 3 * 1024 * MIB])
        age = rng.choice([0.25, 1.5, 2.5, 6.5, 7.5, 29.5, 31.5, 400.5])
        files.append(((d + "/" if d else "") + name, size, age))
    return tree(root, files)


def cases(workdir):
    j = os.path.join
    s = tree(j(workdir, "t-sample"), SAMPLE)
    e = edge(j(workdir, "t-edge"))
    r = random_tree(j(workdir, "t-random dir"), 12, 4000)
    return [
        {"name": "sample", "desc": "the practice tree, 7 days, 10M", "exit_code": True, "args": [s, "7", "10M"]},
        {"name": "sample-all", "desc": "0 days, 0 bytes: every regular file", "exit_code": True, "args": [s, "0", "0"]},
        {"name": "sample-bytes", "desc": "plain byte count, no suffix", "exit_code": True,
         "args": [s + "/", "30", "1048576"]},
        {"name": "sample-gig", "desc": "G suffix", "exit_code": True, "args": [s, "1", "1G"]},
        {"name": "none", "desc": "nothing qualifies: just the total", "exit_code": True, "args": [s, "365", "1K"]},
        {"name": "edge", "desc": "awkward names, symlinks, exact size, 1.5 days", "exit_code": True,
         "args": [e, "1", "1K"]},
        {"name": "random", "desc": "4,000 files, a directory name with a space", "exit_code": True,
         "args": [r, "7", "1M"]},
        {"name": "random-k", "desc": "same tree, 30 days, 1K", "exit_code": True, "args": [r, "30", "1K"]},
        {"name": "bad-count", "desc": "two arguments: exit 2, nothing on stdout", "exit_code": True, "args": [s, "7"]},
        {"name": "bad-days", "desc": "DAYS not a whole number: exit 2", "exit_code": True, "args": [s, "1.5", "1K"]},
        {"name": "bad-size", "desc": "MINSIZE with a bad unit: exit 2", "exit_code": True, "args": [s, "7", "10MB"]},
        {"name": "bad-dir", "desc": "DIR is not a directory: exit 2", "exit_code": True,
         "args": [j(s, "tmp", "core.12345"), "7", "1K"]},
    ]


if __name__ == "__main__":
    if sys.argv[1:2] == ["sample"] and len(sys.argv) == 3:
        tree(os.path.join(sys.argv[2], "tree"), SAMPLE)
    else:
        sys.exit("usage: gen.py sample <dir>")
