"""Test-case generator for s6-error-burst-alerts.

Builds event streams only. verify.sh holds the sha256 of the expected output for
each case, never the output itself. `python3 gen.py sample` prints the practice
stream that setup.sh writes.
"""
import random
import sys

SERVICES = ["checkout", "payments", "search", "ray-head", "ingest", "auth", "cdn-edge", "billing"]
MSGS = {"INFO": ["request ok", "cache warm", "heartbeat"],
        "WARN": ["slow upstream 812ms", "retrying", "pool 90% used"],
        "ERROR": ["upstream 503", "timeout talking to redis", "OOMKilled sidecar", "connection reset by peer"]}


def text(lines):
    return ("\n".join(lines) + "\n").encode()


def stream(seed, n, services, start=1794800000, junk=0.0):
    rng = random.Random(seed)
    t = start
    out = []
    burst = {}
    for _ in range(n):
        t += rng.choice([0, 0, 0, 1, 1, 2, 3, 5])
        svc = rng.choice(services)
        if rng.random() < 0.01:
            burst[svc] = rng.randint(10, 60)
        if burst.get(svc, 0) > 0:
            burst[svc] -= 1
            lvl = "ERROR" if rng.random() < 0.7 else "WARN"
        else:
            lvl = rng.choices(["INFO", "WARN", "ERROR"], [80, 15, 5])[0]
        line = "%d %s %s %s" % (t, svc, lvl, rng.choice(MSGS[lvl]))
        if rng.random() < junk:
            line = rng.choice([
                "", "   ", "--- log rotated ---", "%d %s" % (t, svc), "%d %s error lower case" % (t, svc),
                "t%d %s ERROR bad ts" % (t, svc), "%d.5 %s ERROR float ts" % (t, svc), "-%d %s ERROR neg" % (t, svc),
            ])
        out.append(line)
    return text(out)


def sample():
    return stream(5, 150, SERVICES[:3], junk=0.03)


def edge():
    return text([
        "100 api ERROR a",
        "101 api ERROR b",
        "102 api INFO fine",
        "102 api ERROR c",            # third error inside 10s: ALERT at 102
        "105 api ERROR d",            # already alerting: nothing
        "107 db ERROR x",
        "107 db ERROR y",
        "107 db ERROR z",             # three at the same second
        "garbage line",
        "111 web INFO tick",          # any service's line moves the clock for every alert
        "112 web INFO tick",
        "115 api ERROR e",
        "115 api ERROR f",
        "116 api ERROR g",
        "117 db WARN only a warning",
        "120 api ERROR h",
        "200 api INFO done",
        "200",
        "200 api",
    ])


def reclear():
    # clear and re-alert on the same line: W=7, K=3
    return text(["0 svc ERROR a", "5 svc ERROR b", "6 svc ERROR c", "7 svc ERROR d", "20 svc INFO x"])


def cases(workdir):
    return [
        {"name": "sample", "desc": "the practice stream, W=60 K=3", "args": ["60", "3"], "stdin": sample()},
        {"name": "empty", "desc": "no input", "args": ["60", "4"], "stdin": b""},
        {"name": "only-junk", "desc": "nothing valid", "args": ["10", "1"],
         "stdin": text(["", "hello", "12 svc", "x svc ERROR y", "3 svc FATAL y"])},
        {"name": "k-one", "desc": "every error alerts, W=1 K=1", "args": ["1", "1"],
         "stdin": text(["5 a ERROR x", "5 a ERROR x", "6 a ERROR x", "6 b INFO y", "8 b ERROR z", "8 a INFO q"])},
        {"name": "edge", "desc": "window edges, same-second bursts, clock moves", "args": ["10", "3"], "stdin": edge()},
        {"name": "reclear", "desc": "clear then re-alert on one line", "args": ["7", "3"], "stdin": reclear()},
        {"name": "medium", "desc": "5k events", "args": ["30", "5"], "stdin": stream(31, 5000, SERVICES, junk=0.02)},
        {"name": "big", "desc": "300k events, wide window", "args": ["3600", "25"],
         "stdin": stream(2026, 300000, SERVICES, junk=0.01)},
        {"name": "big-tight", "desc": "300k events, tight window", "args": ["20", "6"],
         "stdin": stream(1111, 300000, SERVICES * 3, junk=0.01)},
    ]


if __name__ == "__main__":
    if sys.argv[1:] == ["sample"]:
        sys.stdout.write(sample().decode())
    else:
        sys.exit("usage: gen.py sample")
