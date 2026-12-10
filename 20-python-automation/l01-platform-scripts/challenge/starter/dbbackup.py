#!/usr/bin/env python3
"""Nightly database dumps. Runs from cron on the backup host.

Reads dbbackup.toml (or the file named by $DBBACKUP_CONFIG) and dumps every database
listed in it into output_dir/<name>.dump with the dump command.
"""

import json
import os
import subprocess
import sys
import tomllib


def load_config():
    path = os.environ.get("DBBACKUP_CONFIG", "dbbackup.toml")
    with open(path, "rb") as f:
        return tomllib.load(f)


def backup_one(cfg, name):
    out = os.path.join(cfg["output_dir"], name + ".dump")
    cmd = cfg.get("dump_command", "dumpdb")
    password = os.environ.get("DBBACKUP_PASSWORD", "")
    print(f"dumping {name} to {out}")
    subprocess.run(f"{cmd} --format=custom --password={password} {name} > {out}", shell=True)
    print(f"ok {name}")
    return True


def main():
    cfg = load_config()
    os.makedirs(cfg["output_dir"], exist_ok=True)
    ok, failed = [], []
    for name in cfg["databases"]:
        try:
            if backup_one(cfg, name):
                ok.append(name)
        except Exception:
            failed.append(name)
    print(json.dumps({"ok": ok, "failed": failed}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
