#!/usr/bin/env python3
"""labeler: give Deployments and Cloud Storage buckets an `owner` label.

    labeler.py k8s --namespace NS --owners FILE [--context CTX] [--selector SEL] [--apply] [--watch SECONDS]
    labeler.py gcs --project PROJECT --owners FILE [--apply]

The command line is done. The two backends are yours: see the challenge README for the
contract. Use the official clients from .venv/: `kubernetes` and `google-cloud-storage`.
"""

from __future__ import annotations

import argparse
import json
import logging
import sys
from pathlib import Path

import yaml

log = logging.getLogger("labeler")


def load_owners(path: Path) -> dict[str, str]:
    """app name -> team, from a YAML mapping."""
    with path.open() as f:
        return yaml.safe_load(f)


def run_k8s(args: argparse.Namespace, owners: dict[str, str]) -> dict:
    """Label the selected Deployments in args.namespace. Returns the summary object."""
    raise NotImplementedError("k8s backend")


def run_gcs(args: argparse.Namespace, owners: dict[str, str]) -> dict:
    """Label the buckets in args.project. Returns the summary object."""
    raise NotImplementedError("gcs backend")


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, stream=sys.stderr, format="%(levelname)s %(message)s")
    ap = argparse.ArgumentParser(prog="labeler")
    sub = ap.add_subparsers(dest="backend", required=True)
    k = sub.add_parser("k8s", help="label Deployments in one namespace")
    k.add_argument("--context", help="kubeconfig context (default: the current one)")
    k.add_argument("--namespace", required=True)
    k.add_argument("--selector", help="label selector, e.g. app.kubernetes.io/part-of=shop")
    k.add_argument("--watch", type=float, default=0, help="keep watching for this many seconds")
    g = sub.add_parser("gcs", help="label the buckets of one project")
    g.add_argument("--project", required=True)
    for p in (k, g):
        p.add_argument("--owners", required=True, type=Path, help="YAML: app name -> team")
        p.add_argument("--apply", action="store_true", help="make the changes (default: only report)")
    args = ap.parse_args(argv)

    owners = load_owners(args.owners)
    summary = run_k8s(args, owners) if args.backend == "k8s" else run_gcs(args, owners)
    print(json.dumps(summary))
    return 0


if __name__ == "__main__":
    sys.exit(main())
