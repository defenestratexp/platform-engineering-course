"""Test-case generator for s7-latency-percentiles.

Builds inputs only. verify.sh holds the sha256 of the expected output for each
case, never the output itself. `python3 gen.py sample` prints the practice
input that setup.sh writes.
"""
import random
import sys

ENDPOINTS = [
    ("GET", "/api/v1/users"), ("GET", "/api/v1/orders"), ("POST", "/api/v1/orders"),
    ("GET", "/healthz"), ("GET", "/api/v1/search"), ("PUT", "/api/v1/cart"),
    ("DELETE", "/api/v1/cart"), ("GET", "/static/app.js"), ("POST", "/api/v1/login"),
]
UAS = ["curl/8.5.0", "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36", "kube-probe/1.31",
       "python-requests/2.32.3", "Go-http-client/1.1"]


def line(rng, method, target, secs, status=None):
    ip = "10.%d.%d.%d" % (rng.randint(0, 255), rng.randint(0, 255), rng.randint(1, 254))
    status = status or rng.choice([200] * 12 + [201, 204, 301, 404, 500, 502, 503])
    rt = secs if isinstance(secs, str) else "%.3f" % secs
    return '%s - - [24/Nov/2026:10:%02d:%02d +0000] "%s %s HTTP/1.1" %d %d "-" "%s" %s' % (
        ip, rng.randint(0, 59), rng.randint(0, 59), method, target, status, rng.randint(0, 9000),
        rng.choice(UAS), rt)


def target(rng, path):
    if rng.random() < 0.3:
        return "%s?id=%d&page=%d" % (path, rng.randint(1, 999), rng.randint(1, 9))
    return path


def latency(rng, path):
    base = {"/healthz": 0.002, "/static/app.js": 0.004, "/api/v1/search": 0.180}.get(path, 0.040)
    v = rng.expovariate(1 / base)
    if rng.random() < 0.02:
        v += rng.uniform(0.5, 3.0)  # the tail
    return round(v, 3)


def junk(rng):
    return rng.choice([
        "",
        "-- logrotate: reopened log file --",
        '10.1.2.3 - - [24/Nov/2026:10:00:00 +0000] "-" 400 0 "-" "-" 0.000',
        '10.1.2.3 - - [24/Nov/2026:10:00:00 +0000] "GET /api/v1/users HTTP/1.1" 499 0 "-" "curl/8.5.0" -',
        '10.1.2.3 - - [24/Nov/2026:10:00:00 +0000] "\\x16\\x03\\x01" 400 157 "-" "-" 0.001',
        '10.1.2.3 - - [24/Nov/2026:10:00:00 +0000] "GET /api/v1/us',
    ])


def random_log(seed, n, junk_rate=0.01):
    rng = random.Random(seed)
    out = []
    for _ in range(n):
        if rng.random() < junk_rate:
            out.append(junk(rng))
            continue
        method, path = rng.choice(ENDPOINTS)
        out.append(line(rng, method, target(rng, path), latency(rng, path)))
    return ("\n".join(out) + "\n").encode()


def sample():
    return random_log(7, 400, 0.03)


def edge():
    rng = random.Random(1)
    rows = []
    # 100 requests on one endpoint, 1..100 ms: p99 must be 99 ms, not 100 (0.99 * 100 in floats is 99.00000000000001)
    for ms in range(1, 101):
        rows.append(line(rng, "GET", "/api/v1/users", ms / 1000))
    # seconds that do not survive float * 1000 then int(): 1.005 -> 1004.999..., 1.001 -> 1000.999...
    for s in ["1.005", "1.001", "0.057", "2.675", "0.001"]:
        rows.append(line(rng, "POST", "/api/v1/orders", s))
    # one request only: every percentile is that request
    rows.append(line(rng, "GET", "/api/v1/once", "0.420"))
    # query strings are the same endpoint; a different method is a different endpoint
    rows.append(line(rng, "GET", "/api/v1/cart?id=1", "0.010"))
    rows.append(line(rng, "GET", "/api/v1/cart?id=2&x=y", "0.030"))
    rows.append(line(rng, "DELETE", "/api/v1/cart?id=2", "0.030"))
    # ties on p99 and n: falls through to the name
    rows.append(line(rng, "GET", "/b", "0.050"))
    rows.append(line(rng, "GET", "/a", "0.050"))
    rows.append(line(rng, "GET", "/A", "0.050"))
    # junk: missing request time, bad request line, truncated, blank
    rows.append(line(rng, "GET", "/api/v1/users", "-"))
    rows.append('10.0.0.9 - - [24/Nov/2026:10:00:00 +0000] "-" 400 0 "-" "-" 0.000')
    rows.append('10.0.0.9 - - [24/Nov/2026:10:00:00 +0000] "GET /x HTTP/1.1" 200 1 "-" "Mozilla/5.0 (X')
    rows.append("")
    rows.append("   ")
    rows.append('10.0.0.9 - - [24/Nov/2026:10:00:00 +0000] "GET /api/v1/users HTTP/1.1" 200 1 "-" "a b c" fast')
    rng.shuffle(rows)
    return ("\n".join(rows) + "\n").encode()


def cases(workdir):
    rng = random.Random(3)
    tiny = [line(rng, "GET", "/healthz", "0.003"), line(rng, "GET", "/healthz", "0.001"),
            line(rng, "GET", "/healthz", "0.002")]
    return [
        {"name": "sample", "desc": "the practice log", "args": [], "stdin": sample()},
        {"name": "tiny", "desc": "three requests, one endpoint", "args": [], "stdin": ("\n".join(tiny) + "\n").encode()},
        {"name": "empty", "desc": "empty log", "args": [], "stdin": b""},
        {"name": "all-junk", "desc": "nothing parseable", "args": [],
         "stdin": b"-- logrotate --\n\n10.0.0.1 - - [x] \"-\" 400 0 \"-\" \"-\" 0.000\n"},
        {"name": "edge", "desc": "integer ranks, float seconds, query strings, ties, junk", "args": [], "stdin": edge()},
        {"name": "medium", "desc": "5k requests", "args": [], "stdin": random_log(11, 5000)},
        {"name": "big", "desc": "400k requests, 10 s limit", "args": [], "stdin": random_log(2026, 400000)},
    ]


if __name__ == "__main__":
    if sys.argv[1:2] == ["sample"]:
        sys.stdout.write(sample().decode())
    else:
        sys.exit("usage: gen.py sample")
