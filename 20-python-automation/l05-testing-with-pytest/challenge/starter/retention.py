#!/usr/bin/env python3
"""retention: prune database dumps in a Cloud Storage bucket by a daily/weekly/monthly policy.

    retention.py --bucket B [--prefix P] [--keep-daily N] [--keep-weekly N]
                 [--keep-monthly N] [--dry-run] [--now ISO8601]
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import re
import subprocess
import sys
import urllib.request
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timezone

log = logging.getLogger("retention")

NAME_RE = re.compile(r"(?P<db>[a-z0-9][a-z0-9-]*)-(?P<ts>\d{8}T\d{6})Z\.dump")


@dataclass(frozen=True)
class Backup:
    url: str
    db: str
    taken: datetime


@dataclass(frozen=True)
class Policy:
    daily: int = 7
    weekly: int = 4
    monthly: int = 6


def parse_name(url: str) -> Backup | None:
    base = url.rsplit("/", 1)[-1]
    m = NAME_RE.fullmatch(base)
    if m is None:
        return None
    try:
        taken = datetime.strptime(m["ts"], "%Y%m%dT%H%M%S").replace(tzinfo=timezone.utc)
    except ValueError:
        return None
    return Backup(url=url, db=m["db"], taken=taken)


def day_key(t: datetime) -> object:
    return t.date()


def week_key(t: datetime) -> object:
    return (t.year, int(t.strftime("%U")))


def month_key(t: datetime) -> object:
    return (t.year, t.month)


def newest_first(backups: list[Backup]) -> list[Backup]:
    return sorted(backups, key=lambda b: (b.taken, b.url), reverse=True)


def plan(backups: list[Backup], now: datetime, policy: Policy) -> tuple[list[Backup], list[Backup]]:
    if min(policy.daily, policy.weekly, policy.monthly) < 0:
        raise ValueError("keep counts must be >= 0")
    by_db: dict[str, list[Backup]] = defaultdict(list)
    for b in backups:
        by_db[b.db].append(b)
    keep: set[Backup] = set()
    for items in by_db.values():
        items = newest_first(items)
        keep.add(items[0])
        past = items
        for key, n in ((day_key, policy.daily), (week_key, policy.weekly), (month_key, policy.monthly)):
            seen: list[object] = []
            for b in past:
                k = key(b.taken)
                if k in seen:
                    continue
                if len(seen) >= n:
                    break
                seen.append(k)
                keep.add(b)
    return newest_first(list(keep)), newest_first([b for b in backups if b not in keep])


def list_backups(bucket: str, prefix: str) -> list[str]:
    out = subprocess.run(["gcloud", "storage", "ls", f"gs://{bucket}/{prefix}"],
                         capture_output=True, text=True, check=True, timeout=60)
    return [line.strip() for line in out.stdout.splitlines() if line.strip()]


def delete(bucket: str, backups: list[Backup]) -> None:
    if not backups:
        return
    urls = [f"gs://{bucket}/{b.url.rsplit('/', 1)[-1]}" for b in backups]
    subprocess.run(["gcloud", "storage", "rm", *urls], capture_output=True, text=True, timeout=600)


def notify(url: str, summary: dict) -> None:
    body = json.dumps(summary).encode()
    req = urllib.request.Request(url, data=body, method="POST", headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            resp.read()
    except (OSError, ValueError) as e:
        log.warning("webhook failed: %s", e)


def nonneg(s: str) -> int:
    n = int(s)
    if n < 0:
        raise argparse.ArgumentTypeError("must be >= 0")
    return n


def utc_time(s: str) -> datetime:
    t = datetime.fromisoformat(s)
    if t.tzinfo is None:
        raise argparse.ArgumentTypeError("--now needs a timezone, e.g. 2026-12-01T00:00:00Z")
    return t.astimezone(timezone.utc)


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, stream=sys.stderr, format="%(levelname)s %(message)s")
    ap = argparse.ArgumentParser(prog="retention")
    ap.add_argument("--bucket", required=True)
    ap.add_argument("--prefix", default="")
    ap.add_argument("--keep-daily", type=nonneg, default=7)
    ap.add_argument("--keep-weekly", type=nonneg, default=4)
    ap.add_argument("--keep-monthly", type=nonneg, default=6)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--now", type=utc_time)
    args = ap.parse_args(argv)
    now = args.now or datetime.now(timezone.utc)
    policy = Policy(args.keep_daily, args.keep_weekly, args.keep_monthly)
    try:
        urls = list_backups(args.bucket, args.prefix)
        backups = [b for b in map(parse_name, urls) if b is not None]
        keep, drop = plan(backups, now, policy)
        if drop and not args.dry_run:
            delete(args.bucket, drop)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired, FileNotFoundError) as e:
        log.error("gcloud failed: %s", e)
        return 1
    print(json.dumps({"kept": [b.url for b in keep], "deleted": [b.url for b in drop], "dry_run": args.dry_run}))
    hook = os.environ.get("RETENTION_WEBHOOK_URL")
    if hook:
        notify(hook, {"bucket": args.bucket, "kept": len(keep), "deleted": len(drop), "dry_run": args.dry_run})
    return 0


if __name__ == "__main__":
    sys.exit(main())
