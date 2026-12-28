#!/usr/bin/env python3
"""A tiny policy decision point (PDP) for the l01 challenge.

A policy enforcement point (the proxy in front of each resource) sends the PDP one request
per access attempt, as JSON, and enforces the answer. The PDP evaluates the request against
the rules in a TOML policy file:

    python3 pdp.py --policy work/policy.toml request.json      one request (file or - for stdin)
    python3 pdp.py --policy work/policy.toml --batch < reqs.jsonl   one JSON request per line
    python3 pdp.py --policy work/policy.toml --check                 just validate the policy

A request looks like:

    {"id": "r1",
     "subject": {"user": "alice", "groups": ["employees"], "mfa": true, "auth_age_min": 20},
     "device":  {"managed": true, "patch_age_days": 5, "disk_encrypted": true},
     "network": {"source_ip": "10.1.2.3"},
     "resource": "wiki", "action": "read"}

Decision: if any rule with effect "deny" matches, deny. Otherwise, if any "allow" rule
matches, allow. Otherwise deny (default deny). Rule order does not matter.

A rule matches when EVERY condition it lists holds (a condition left out always holds):

    name                 required, unique
    effect               "allow" or "deny"   (required)
    resources, actions   lists of names; "*" matches anything   (required)
    users, groups        the subject's user is listed / is in at least one listed group
    mfa                  true: the subject authenticated with MFA
    max_auth_age_min     the subject authenticated at most this many minutes ago
    device_managed       true: the request comes from a managed device
    max_patch_age_days   the device's OS patches are at most this many days old
    disk_encrypted       true: the device's disk is encrypted
    source_cidrs         the source IP is in one of these CIDRs
"""
import argparse
import ipaddress
import json
import sys
import tomllib

KEYS = {
    "name": str, "effect": str, "resources": list, "actions": list, "users": list,
    "groups": list, "mfa": bool, "max_auth_age_min": int, "device_managed": bool,
    "max_patch_age_days": int, "disk_encrypted": bool, "source_cidrs": list,
}


class PolicyError(Exception):
    pass


def load(path):
    try:
        with open(path, "rb") as f:
            doc = tomllib.load(f)
    except (OSError, tomllib.TOMLDecodeError) as e:
        raise PolicyError(f"{path}: {e}")
    rules = doc.get("rule")
    if not isinstance(rules, list) or not rules:
        raise PolicyError(f"{path}: no [[rule]] tables")
    seen = set()
    for i, r in enumerate(rules, 1):
        where = f"rule #{i} ({r.get('name', 'unnamed')})"
        for k, v in r.items():
            if k not in KEYS:
                raise PolicyError(f"{where}: unknown key '{k}'")
            if not isinstance(v, KEYS[k]) or (KEYS[k] is int and isinstance(v, bool)):
                raise PolicyError(f"{where}: '{k}' must be a {KEYS[k].__name__}")
        for k in ("name", "effect", "resources", "actions"):
            if k not in r:
                raise PolicyError(f"{where}: missing '{k}'")
        if r["effect"] not in ("allow", "deny"):
            raise PolicyError(f"{where}: effect must be 'allow' or 'deny'")
        if r["name"] in seen:
            raise PolicyError(f"{where}: duplicate name")
        seen.add(r["name"])
        for c in r.get("source_cidrs", []):
            try:
                ipaddress.ip_network(c, strict=False)
            except ValueError:
                raise PolicyError(f"{where}: bad CIDR '{c}'")
    return rules


def matches(rule, req):
    s, d, n = req.get("subject", {}), req.get("device", {}), req.get("network", {})
    if "*" not in rule["resources"] and req.get("resource") not in rule["resources"]:
        return False
    if "*" not in rule["actions"] and req.get("action") not in rule["actions"]:
        return False
    if "users" in rule and s.get("user") not in rule["users"]:
        return False
    if "groups" in rule and not set(s.get("groups", [])) & set(rule["groups"]):
        return False
    if rule.get("mfa") and not s.get("mfa"):
        return False
    if "max_auth_age_min" in rule and s.get("auth_age_min", 10**9) > rule["max_auth_age_min"]:
        return False
    if rule.get("device_managed") and not d.get("managed"):
        return False
    if "max_patch_age_days" in rule and d.get("patch_age_days", 10**9) > rule["max_patch_age_days"]:
        return False
    if rule.get("disk_encrypted") and not d.get("disk_encrypted"):
        return False
    if "source_cidrs" in rule:
        try:
            ip = ipaddress.ip_address(n.get("source_ip", ""))
        except ValueError:
            return False
        if not any(ip in ipaddress.ip_network(c, strict=False) for c in rule["source_cidrs"]):
            return False
    return True


def decide(rules, req):
    hit = [r for r in rules if matches(r, req)]
    deny = [r["name"] for r in hit if r["effect"] == "deny"]
    if deny:
        return {"id": req.get("id"), "decision": "deny", "rules": deny}
    allow = [r["name"] for r in hit if r["effect"] == "allow"]
    if allow:
        return {"id": req.get("id"), "decision": "allow", "rules": allow}
    return {"id": req.get("id"), "decision": "deny", "rules": ["(default deny)"]}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--policy", required=True)
    ap.add_argument("--batch", action="store_true", help="JSON lines on stdin")
    ap.add_argument("--check", action="store_true", help="only validate the policy")
    ap.add_argument("request", nargs="?", default="-")
    a = ap.parse_args()
    try:
        rules = load(a.policy)
    except PolicyError as e:
        print(f"policy error: {e}", file=sys.stderr)
        return 2
    if a.check:
        print(f"ok: {len(rules)} rules")
        return 0
    if a.batch:
        for line in sys.stdin:
            if line.strip():
                print(json.dumps(decide(rules, json.loads(line))))
        return 0
    src = sys.stdin if a.request == "-" else open(a.request)
    print(json.dumps(decide(rules, json.load(src)), indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
