"""Test-case generator for p8-adoption-report.

Builds inputs only: a directory of toolenv audit logs (*.jsonl, one per host), a teams.json,
an as-of date and a minimum supported version per case. verify.sh holds the sha256 of the
expected output for each case, never the output. `python3 gen.py sample <dir>` writes the
practice data that setup.sh makes.

Don't read the case list below before you're done: it names every trap.
"""
import datetime
import json
import os
import random
import sys

TEAMS = {"teams": ["data", "mobile", "payments", "search", "sre"],
         "users": {"ana": "payments", "bo": "payments", "cy": "search", "dee": "search",
                   "eli": "sre", "fay": "sre", "gus": "data"}}


def ev(time, user, tool="terraform", version="1.2.0", result="ok", args=("plan",), env=""):
    return {"time": time, "user": user, "tool": tool, "args": list(args),
            "image": f"registry.example.com/tools/{tool}:1.9.8", "cwd": f"/home/{user}/src/infra",
            "env": env, "result": result, "exit": {"ok": 0, "blocked": 6, "error": 1, "refused": 3}[result],
            "toolenv_version": version}


def write(d, files, teams=TEAMS):
    os.makedirs(os.path.join(d, "audit"), exist_ok=True)
    for name, lines in files.items():
        with open(os.path.join(d, "audit", name), "w") as fh:
            for l in lines:
                fh.write((l if isinstance(l, str) else json.dumps(l)) + "\n")
    with open(os.path.join(d, "teams.json"), "w") as fh:
        json.dump(teams, fh, indent=1)
    return [os.path.join(d, "audit"), os.path.join(d, "teams.json")]


def case_basic():
    return ({"host-a.jsonl": [ev("2026-11-20T10:00:00Z", "ana"), ev("2026-11-21T10:00:00Z", "bo", "kubectl")],
            "host-b.jsonl": [ev("2026-11-22T09:00:00Z", "cy", "kubectl")]}, "2026-11-27", "1.2.0")


def case_window():
    return ({"a.jsonl": [ev("2026-10-30T23:59:59Z", "ana"),          # day 28 back: out
                        ev("2026-10-31T00:00:00Z", "ana"),          # first day in
                        ev("2026-11-27T23:59:59Z", "bo"),           # last day in
                        ev("2026-11-28T00:00:00Z", "bo"),           # after: out
                        ev("2026-11-27T20:00:00-08:00", "cy"),      # = 11-28 04:00Z: out
                        ev("2026-10-31T01:00:00+05:00", "cy")]},    # = 10-30 20:00Z: out
            "2026-11-27", "1.0.0")


def case_versions():
    return ({"a.jsonl": [ev("2026-11-20T10:00:00Z", "ana", version="1.9.3"),
                        ev("2026-11-20T11:00:00Z", "bo", version="v1.10.0"),
                        ev("2026-11-20T12:00:00Z", "cy", version="1.10.0-rc.2"),
                        ev("2026-11-20T13:00:00Z", "dee", version="1.10.0-rc.10"),
                        ev("2026-11-20T14:00:00Z", "eli", version="1.10.0"),
                        ev("2026-11-21T14:00:00Z", "fay", version="2.0.0-alpha")]},
            "2026-11-27", "1.10.0")


def case_dupes_malformed():
    a = ev("2026-11-20T10:00:00Z", "ana")
    return ({"host-a.jsonl": [a, "", "{not json", json.dumps({"time": "2026-11-20T10:00:00Z"}),
                          ev("2026-11-20T10:00:00Z", "ana", args=("apply",), result="blocked", env="prod")],
            "host-a-copy.jsonl": [a, "   ", json.dumps(dict(a, exit="0")), json.dumps(dict(a, toolenv_version="latest")),
                               json.dumps(dict(a, time="yesterday")), json.dumps(dict(a, time="2026-11-20T10:00:00"))],
            "notes.txt": ["not a log"]}, "2026-11-27", "1.0.0")


def case_unknown():
    return ({"a.jsonl": [ev("2026-11-25T10:00:00Z", "zed", "aws"), ev("2026-11-25T10:05:00Z", "zed", "aws"),
                        ev("2026-11-25T11:00:00Z", "gus", "aws")]}, "2026-11-27", "1.0.0")


def case_ties():
    return ({"a.jsonl": [ev("2026-11-20T10:00:00Z", "ana", "kubectl"), ev("2026-11-20T10:00:01Z", "eli", "aws"),
                        ev("2026-11-20T10:00:02Z", "cy", "Helm"), ev("2026-11-20T10:00:03Z", "dee", "helm"),
                        ev("2026-11-20T10:00:04Z", "gus", "terraform")]}, "2026-11-27", "1.0.0")


def case_big():
    rnd = random.Random(4127)
    users = list(TEAMS["users"]) + ["zed", "yan"]
    tools = ["terraform", "kubectl", "aws", "helm", "jira"]
    vers = ["1.0.0", "1.1.0", "1.2.0", "1.2.1", "v1.3.0", "1.3.0-rc.1"]
    lines = []
    for i in range(30000):
        when = datetime.datetime(2026, 10, 1, tzinfo=datetime.timezone.utc) + datetime.timedelta(seconds=rnd.randrange(60 * 86400))
        t = when.strftime("%Y-%m-%dT%H:%M:%SZ")
        lines.append(ev(t, rnd.choice(users), rnd.choice(tools), rnd.choice(vers),
                        rnd.choice(["ok"] * 8 + ["error", "blocked"]), (rnd.choice(["plan", "apply", "get"]), str(i))))
    half = len(lines) // 2
    return ({"h1.jsonl": lines[:half], "h2.jsonl": lines[half - 500:] + ["{oops"] * 3}, "2026-11-27", "1.2.0")


def case_sample():
    return ({"host-a.jsonl": [ev("2026-11-03T16:20:00Z", "ana", version="1.1.0"),
                          ev("2026-11-12T09:00:00Z", "ana", "kubectl", "1.2.0"),
                          ev("2026-11-12T09:30:00Z", "cy", args=("apply",), result="blocked", env="prod"),
                          "{truncated"],
            "host-b.jsonl": [ev("2026-10-01T08:00:00Z", "eli")]}, "2026-11-27", "1.2.0")


CASES = [
    ("basic", "three runs, two teams", case_basic),
    ("window", "the 28-day window, time zones", case_window),
    ("versions", "semver order and prereleases", case_versions),
    ("dupes-malformed", "the same line shipped twice, and bad lines", case_dupes_malformed),
    ("unknown", "users no team claims", case_unknown),
    ("ties", "ties and case", case_ties),
    ("big", "30,000 events", case_big),
]


def cases(workdir):
    out = []
    for name, desc, fn in CASES:
        files, as_of, minv = fn()
        args = write(os.path.join(workdir, name, "in"), files)
        out.append({"name": name, "desc": desc, "args": args + [as_of, minv]})
    return out


if __name__ == "__main__" and sys.argv[1:2] == ["sample"]:
    files, as_of, minv = case_sample()
    write(sys.argv[2], files)
    print(as_of, minv)
