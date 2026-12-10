#!/usr/bin/env python3
"""featctl: manage the feature-flag file.

Started by someone who has since moved teams. `list` and `get` mostly work; `set` and
`ramp` were "nearly done". See the challenge README for the contract.
"""

import argparse
import json
import sys
import time


def build_parser():
    p = argparse.ArgumentParser(prog="featctl")
    p.add_argument("--file", default="flags.json")
    p.add_argument("-o", "--output", default="table")
    sub = p.add_subparsers(dest="command")

    ls = sub.add_parser("list")
    ls.add_argument("--owner")

    g = sub.add_parser("get")
    g.add_argument("name")

    st = sub.add_parser("set")
    st.add_argument("name")
    st.add_argument("--enabled", action="store_true")
    st.add_argument("--rollout", type=int)

    r = sub.add_parser("ramp")
    r.add_argument("name")
    r.add_argument("--to", type=int)
    r.add_argument("--step", type=int, default=10)
    r.add_argument("--interval", type=float, default=1.0)
    return p


def load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception as e:
        print(f"error: {e}")
        sys.exit(1)


def find(data, name):
    for f in data["flags"]:
        if f["name"] == name:
            return f
    print(f"error: no flag {name}")
    sys.exit(1)


def print_table(flags):
    print(f"{'NAME':<20} {'ENABLED':<8} {'ROLLOUT':<8} OWNER")
    for f in flags:
        print(f"{f['name']:<20} {str(f['enabled']).lower():<8} {f['rollout']:<8} {f.get('owner', '-')}")


def main():
    args = build_parser().parse_args()
    data = load(args.file)

    if args.command == "list":
        flags = [f for f in data["flags"] if args.owner is None or f.get("owner") == args.owner]
        if args.output == "json":
            print(json.dumps(flags, indent=2))
        else:
            print_table(flags)

    elif args.command == "get":
        f = find(data, args.name)
        if args.output == "json":
            print(json.dumps(f, indent=2))
        else:
            print_table([f])

    elif args.command == "set":
        f = find(data, args.name)
        f["enabled"] = args.enabled
        if args.rollout is not None:
            f["rollout"] = args.rollout
        with open(args.file, "w") as out:
            json.dump(data, out, indent=2)
        print(f"flag/{args.name} updated")

    elif args.command == "ramp":
        f = find(data, args.name)
        while f["rollout"] < args.to:
            time.sleep(args.interval)
            f["rollout"] = f["rollout"] + args.step
            with open(args.file, "w") as out:
                json.dump(data, out, indent=2)
            print(f"flag/{args.name} rollout={f['rollout']}")


if __name__ == "__main__":
    main()
