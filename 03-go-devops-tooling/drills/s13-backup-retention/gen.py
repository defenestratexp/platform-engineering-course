"""Test-case generator for s13-backup-retention.

Builds a backup directory per case under the verify workdir. After your script
runs, the grader appends a listing of what is left in that directory to your
output before hashing, so deleting the wrong file (or anything at all in a dry
run) fails the case. verify.sh holds only hashes.
`python3 gen.py sample <dir>` builds the practice directory that setup.sh creates.
"""
import os
import random
import shutil
import sys
import time


def stamp(rng_or_day, hour=2, minute=0):
    return "202611%02d-%02d%02d00" % (rng_or_day, hour, minute)


SAMPLE = (
    ["orders-%s.sql.gz" % stamp(d) for d in range(10, 25)]
    + ["users-%s.sql.gz" % stamp(d, 3) for d in (1, 5, 9, 13, 17, 21)]
    + ["orders-eu-%s.sql.gz" % stamp(d) for d in range(16, 25)]
    + ["orders-latest.sql.gz", "README.txt", "users-20261124-030000.sql.gz.partial"]
)


def build(root, names, extra=None, scramble_seed=1):
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(root)
    rng = random.Random(scramble_seed)
    for n in names:
        p = os.path.join(root, n)
        with open(p, "wb") as fh:
            fh.write(b"backup\n")
        # a restore copied everything, so mtimes say nothing about age
        t = time.time() - rng.randint(0, 60) * 86400
        os.utime(p, (t, t))
    if extra:
        extra(root)
    return root


def lister(root):
    def post():
        names = sorted(os.listdir(root), key=lambda s: s.encode()) if os.path.isdir(root) else ["<directory gone>"]
        return ("--- left in dir ---\n" + "".join(n + "\n" for n in names)).encode()
    return post


def edge_extra(root):
    os.makedirs(os.path.join(root, "orders-20261101-020000.sql.gz"))      # a directory: never touched
    os.symlink("orders-20261124-020000.sql.gz", os.path.join(root, "orders-20261199-020000.sql.gz"))


EDGE = (
    ["orders-%s.sql.gz" % stamp(d) for d in (20, 21, 22, 23, 24)]
    + ["my db-%s.sql.gz" % stamp(d) for d in (1, 2, 3)]                  # spaces in the db name
    + ["-rf-%s.sql.gz" % stamp(d) for d in (1, 2, 3)]                    # a db name that looks like a flag
    + [".hidden-%s.sql.gz" % stamp(d) for d in (1, 2, 3)]
    + ["a-20261101-000000-%s.sql.gz" % stamp(d) for d in (5, 6)]         # db "a-20261101-000000"
    + ["a-%s.sql.gz" % stamp(d) for d in (5, 6, 7)]                      # db "a"
    + ["orders-%s.sql.gz" % "20261124-1900", "orders-2026112-020000.sql.gz",
       "orders-20261124-020000.sql", "orders-20261124-020000.SQL.GZ", "-20261124-020000.sql.gz"]
    + ["solo-%s.sql.gz" % stamp(3)]
)


def random_names(seed, n):
    rng = random.Random(seed)
    dbs = ["orders", "users", "billing-eu", "billing-us", "search_idx", "audit log"]
    names = set()
    while len(names) < n:
        names.add("%s-2026%02d%02d-%02d%02d%02d.sql.gz" % (rng.choice(dbs), rng.randint(1, 12), rng.randint(1, 28),
                                                           rng.randint(0, 23), rng.randint(0, 59), rng.randint(0, 59)))
    return sorted(names)


def cases(workdir):
    j = os.path.join
    c = []

    def add(name, desc, names, args, extra=None):
        root = build(j(workdir, "d-" + name), names, extra)
        c.append({"name": name, "desc": desc, "exit_code": True, "post": lister(root),
                  "args": [a if a != "DIR" else root for a in args]})

    add("sample", "the practice directory, defaults", SAMPLE, ["DIR"])
    add("sample-k3", "-k 3", SAMPLE, ["-k", "3", "DIR"])
    add("dry-run", "-n deletes nothing", SAMPLE, ["-n", "-k", "2", "DIR"])
    add("flags-order", "-k before -n", SAMPLE, ["-k", "4", "-n", "DIR"])
    add("keep-all", "KEEP larger than every db", SAMPLE, ["-k", "50", "DIR"])
    add("empty", "an empty directory", [], ["DIR"])
    add("edge", "spaces, dashes, hidden files, look-alikes, a directory, a symlink", EDGE, ["-k", "2", "DIR"],
        edge_extra)
    add("random", "600 backups over six dbs, keep 5", random_names(4, 600), ["-k", "5", "DIR"])
    add("bad-keep-zero", "-k 0 is refused: exit 2, nothing deleted", SAMPLE, ["-k", "0", "DIR"])
    add("bad-keep-word", "-k seven: exit 2", SAMPLE, ["-k", "seven", "DIR"])
    add("bad-flag", "unknown option: exit 2", SAMPLE, ["-f", "DIR"])
    add("bad-args", "two directories: exit 2", SAMPLE, ["DIR", "DIR"])
    add("bad-dir", "DIR missing: exit 2", SAMPLE, ["-n"])
    return c


if __name__ == "__main__":
    if sys.argv[1:2] == ["sample"] and len(sys.argv) == 3:
        build(os.path.join(sys.argv[2], "backups"), SAMPLE)
    else:
        sys.exit("usage: gen.py sample <dir>")
