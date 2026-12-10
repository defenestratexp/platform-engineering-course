#!/usr/bin/env python3
"""Weekly compliance report: which instances break the labelling and placement policy.

    invreport.py --api URL --policy policy.yaml --out report.json
"""

import argparse
import json
import logging
import os
import sys

import httpx
import yaml

log = logging.getLogger("invreport")


def fetch_all(api, token, page_size):
    headers = {"Authorization": f"Bearer {token}"}
    log.info("calling %s with headers %s", api, headers)
    client = httpx.Client(base_url=api, headers=headers, timeout=None)
    items = []
    token_param = None
    while True:
        params = {"page_size": page_size}
        if token_param:
            params["page_token"] = token_param
        resp = client.get("/v1/instances", params=params)
        resp.raise_for_status()
        page = resp.json()
        items.extend(page["items"])
        if len(page["items"]) < page_size:
            break
        token_param = page["next_page_token"]
    return items


def check(items, policy):
    violations = []
    for it in items:
        problems = []
        for label in policy.get("required_labels", []):
            if label not in it["labels"]:
                problems.append(f"missing label: {label}")
        zones = policy.get("allowed_zones")
        if zones and it["zone"] not in zones:
            problems.append(f"zone not allowed: {it['zone']}")
        if problems:
            violations.append({"id": it["id"], "name": it["name"], "problems": problems})
    return violations


def main():
    logging.basicConfig(level=logging.INFO, stream=sys.stderr)
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", required=True)
    ap.add_argument("--policy", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--page-size", type=int, default=10)
    args = ap.parse_args()

    token = os.environ.get("INVENTORY_TOKEN", "")
    items = []
    try:
        items = fetch_all(args.api, token, args.page_size)
    except Exception as e:
        log.error("fetch failed: %s", e)
    with open(args.policy) as f:
        policy = yaml.load(f, Loader=yaml.Loader)
    report = {"total": len(items), "violations": check(items, policy)}
    with open(args.out, "w") as f:
        json.dump(report, f, indent=2)
    return 0


if __name__ == "__main__":
    sys.exit(main())
