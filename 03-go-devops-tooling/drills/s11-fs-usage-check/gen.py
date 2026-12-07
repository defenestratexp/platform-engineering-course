"""Test-case generator for s11-fs-usage-check.

Builds inputs only (df output on stdin or in files under the verify workdir).
verify.sh holds the sha256 of the expected output plus exit code for each case,
never the output itself. `python3 gen.py sample <dir>` writes the practice
files that setup.sh creates.
"""
import os
import random
import sys

DF_HEAD = "Filesystem     1024-blocks      Used Available Capacity Mounted on"
DFI_HEAD = "Filesystem      Inodes   IUsed    IFree IUse% Mounted on"


def df(rows, head=DF_HEAD):
    out = [head]
    for fs, pct, mount in rows:
        if pct == "-":
            out.append("%-14s %11s %9s %9s %8s %s" % (fs, "0", "0", "0", "-", mount))
            continue
        total = 1000000
        used = total * pct // 100
        out.append("%-14s %11d %9d %9d %7d%% %s" % (fs, total, used, total - used, pct, mount))
    return ("\n".join(out) + "\n").encode()


SAMPLE = [
    ("/dev/nvme0n1p2", 41, "/"),
    ("tmpfs", 1, "/run"),
    ("/dev/nvme0n1p1", 7, "/boot/efi"),
    ("/dev/sdb1", 91, "/var/lib/docker"),
    ("/dev/sdc1", 84, "/mnt/My Passport"),
    ("nas:/media", 79, "/mnt/nas/media"),
]
SAMPLE_I = [
    ("/dev/nvme0n1p2", 12, "/"),
    ("tmpfs", 1, "/run"),
    ("/dev/nvme0n1p1", "-", "/boot/efi"),
    ("/dev/sdb1", 97, "/var/lib/docker"),
]


def put(workdir, name, data):
    p = os.path.join(workdir, name)
    with open(p, "wb") as fh:
        fh.write(data)
    return p


def random_rows(seed, n):
    rng = random.Random(seed)
    rows = []
    for i in range(n):
        pct = rng.choice(["-"] + list(range(0, 101)) + [99, 100, 95, 85, 80, 90])
        mount = rng.choice(["/srv/data%d" % i, "/mnt/vol %d" % i, "/var/lib/kubelet/pods/%x/volumes" % i])
        rows.append(("/dev/vd%d" % i, pct, mount))
    return rows


def cases(workdir):
    all_ok = df([("/dev/sda1", 10, "/"), ("tmpfs", 0, "/dev/shm")])
    edge = df([("/dev/a", 80, "/at-warn"), ("/dev/b", 79, "/just-under"), ("/dev/c", 90, "/at-crit"),
               ("/dev/d", 100, "/full"), ("/dev/e", "-", "/no-inodes"), ("/dev/f", 95, "/mnt/two  spaces "),
               ("/dev/g", 0, "/empty")])
    edge += b"garbage line from a wrapped df\n\n/dev/h 1 2 3 4%\n"
    big = df(random_rows(7, 3000))
    return [
        {"name": "sample", "desc": "the practice df, defaults", "exit_code": True, "args": [], "stdin": df(SAMPLE)},
        {"name": "sample-file", "desc": "same df from a FILE argument", "exit_code": True,
         "args": [put(workdir, "sample.df", df(SAMPLE))], "stdin": b""},
        {"name": "inodes", "desc": "-i with an inode-less filesystem", "exit_code": True,
         "args": ["-i", "-w", "50", "-c", "98", put(workdir, "inodes.df", df(SAMPLE_I, DFI_HEAD))], "stdin": b""},
        {"name": "all-ok", "desc": "nothing over: exit 0", "exit_code": True, "args": [], "stdin": all_ok},
        {"name": "warn-only", "desc": "custom thresholds, warnings only: exit 1", "exit_code": True,
         "args": ["-w", "40", "-c", "95"], "stdin": df(SAMPLE)},
        {"name": "edge", "desc": "exact thresholds, 100%, '-', spaces in mounts, junk", "exit_code": True,
         "args": ["-c", "90", "-w", "80", "-"], "stdin": edge},
        {"name": "equal", "desc": "warn == crit is allowed", "exit_code": True,
         "args": ["-w", "84", "-c", "84"], "stdin": df(SAMPLE)},
        {"name": "header-only", "desc": "no filesystems: exit 3", "exit_code": True, "args": [],
         "stdin": (DF_HEAD + "\n").encode()},
        {"name": "missing-file", "desc": "unreadable FILE: exit 3", "exit_code": True,
         "args": ["no-such.df"], "stdin": b""},
        {"name": "bad-flag", "desc": "unknown option: exit 3", "exit_code": True, "args": ["-x"], "stdin": df(SAMPLE)},
        {"name": "bad-number", "desc": "non-numeric threshold: exit 3", "exit_code": True,
         "args": ["-w", "eighty"], "stdin": df(SAMPLE)},
        {"name": "out-of-range", "desc": "threshold over 100: exit 3", "exit_code": True,
         "args": ["-c", "101"], "stdin": df(SAMPLE)},
        {"name": "inverted", "desc": "warn above crit: exit 3", "exit_code": True,
         "args": ["-w", "95", "-c", "90"], "stdin": df(SAMPLE)},
        {"name": "missing-value", "desc": "-c with no value: exit 3", "exit_code": True,
         "args": ["-c"], "stdin": df(SAMPLE)},
        {"name": "two-files", "desc": "more than one FILE: exit 3", "exit_code": True,
         "args": [put(workdir, "a.df", all_ok), put(workdir, "b.df", all_ok)], "stdin": b""},
        {"name": "big", "desc": "3,000 filesystems", "exit_code": True, "args": ["-w", "85"], "stdin": big},
    ]


if __name__ == "__main__":
    if sys.argv[1:2] == ["sample"] and len(sys.argv) == 3:
        put(sys.argv[2], "df.txt", df(SAMPLE))
        put(sys.argv[2], "df-inodes.txt", df(SAMPLE_I, DFI_HEAD))
    else:
        sys.exit("usage: gen.py sample <dir>")
