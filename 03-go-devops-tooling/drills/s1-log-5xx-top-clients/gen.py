"""Test-case generator for s1-log-5xx-top-clients.

Builds inputs only. verify.sh holds the sha256 of the expected output for each
case, never the output itself. `python3 gen.py sample` prints the sample log
that setup.sh writes to sample/access.log.
"""
import random
import sys

METHODS = ["GET", "GET", "GET", "POST", "PUT", "DELETE", "HEAD"]
PATHS = ["/", "/api/cart", "/api/checkout", "/api/items?page=2", "/health", "/static/app.js",
         "/login", "/api/search?q=red%20shoes"]
AGENTS = ["curl/8.4.0", "Mozilla/5.0 (X11; Linux x86_64)", "kube-probe/1.35", "Go-http-client/1.1", "-"]


def ts(rng):
    return "%02d/Nov/2026:%02d:%02d:%02d +0000" % (rng.randint(1, 5), rng.randint(0, 23),
                                                  rng.randint(0, 59), rng.randint(0, 59))


def line(rng, ip, status, user="-", request=None, nbytes=None, tail=True):
    request = request or "%s %s HTTP/1.1" % (rng.choice(METHODS), rng.choice(PATHS))
    nbytes = nbytes if nbytes is not None else str(rng.choice([0, 153, 512, 2048, 19876]))
    s = '%s - %s [%s] "%s" %s %s' % (ip, user, ts(rng), request, status, nbytes)
    if tail:
        s += ' "-" "%s"' % rng.choice(AGENTS)
    return s


def malformed(rng):
    good_ip = "198.51.100.%d" % rng.randint(1, 254)
    return rng.choice([
        "",
        "   ",
        "garbage line with no structure at all",
        '%s - - [%s] "GET / HTTP/1.1"' % (good_ip, ts(rng)),                  # truncated: no status
        '%s - - [%s] "GET / HTTP/1.1" 5xx 12' % (good_ip, ts(rng)),           # status not numeric
        '%s - - [%s] "GET / HTTP/1.1" 5003 12' % (good_ip, ts(rng)),          # four-digit status
        '%s - - [%s] "GET / HTTP/1.1" 600 12' % (good_ip, ts(rng)),           # out of range
        '%s - - [%s] "GET / HTTP/1.1" 099 12' % (good_ip, ts(rng)),           # out of range
        '256.10.0.1 - - [%s] "GET / HTTP/1.1" 502 12' % ts(rng),               # bad octet
        '10.0.0 - - [%s] "GET / HTTP/1.1" 502 12' % ts(rng),                   # three octets
        '10.0.0.1.5 - - [%s] "GET / HTTP/1.1" 502 12' % ts(rng),               # five octets
        'api.internal - - [%s] "GET / HTTP/1.1" 503 12' % ts(rng),             # hostname
        '::1 - - [%s] "GET / HTTP/1.1" 500 12' % ts(rng),                      # IPv6
        '%s - - %s "GET / HTTP/1.1" 500 12' % (good_ip, ts(rng)),             # no brackets
        '%s - - [%s] GET / HTTP/1.1 500 12' % (good_ip, ts(rng)),             # no quotes
        '%s - - [%s] "GET / HTTP/1.1" 500 lots' % (good_ip, ts(rng)),         # bytes not numeric
        '%s  - - [%s] "GET / HTTP/1.1" 500 12' % (good_ip, ts(rng)),          # double space
    ])


def random_ip(rng, pool):
    return rng.choice(pool)


def make_log(seed, n_lines, n_ips, p5xx=0.15, p_bad=0.05):
    rng = random.Random(seed)
    pool = sorted({"%d.%d.%d.%d" % (rng.choice([10, 172, 192, 203, 9, 100]), rng.randint(0, 255),
                                    rng.randint(0, 20), rng.randint(0, 255)) for _ in range(n_ips)})
    out = []
    for _ in range(n_lines):
        r = rng.random()
        if r < p_bad:
            out.append(malformed(rng))
            continue
        status = rng.choice([500, 502, 503, 504, 599]) if rng.random() < p5xx else \
            rng.choice([200, 200, 200, 201, 204, 301, 304, 400, 404, 429, 499])
        out.append(line(rng, random_ip(rng, pool), status,
                        user=rng.choice(["-", "-", "-", "frank", "svc-ci"]),
                        request=rng.choice([None, None, None, "-", "GET /a b c HTTP/1.1"]),
                        nbytes=rng.choice([None, None, "-"]),
                        tail=rng.random() > 0.1))
    return "\n".join(out) + "\n"


def sample():
    return make_log(7, 400, 25, p5xx=0.2, p_bad=0.04)


def ties():
    rng = random.Random(11)
    # every IP gets exactly 3 errors: the order is decided by the tie-break alone,
    # and string order differs from numeric order for all of these
    ips = ["10.0.0.10", "10.0.0.9", "9.255.255.255", "10.0.0.100", "100.0.0.1", "10.0.1.0",
           "2.2.2.2", "10.10.0.0"]
    out = []
    for ip in ips:
        for status in (500, 503, 504, 200, 404):
            out.append(line(rng, ip, status))
    rng.shuffle(out)
    return "\n".join(out) + "\n"


def boundaries():
    rng = random.Random(12)
    out = []
    for status, ip in [(499, "192.0.2.1"), (500, "192.0.2.2"), (599, "192.0.2.3"), (600, "192.0.2.4"),
                       (429, "192.0.2.5"), (503, "192.0.2.2"), (504, "192.0.2.6")]:
        out.append(line(rng, ip, status))
    out.append('192.0.2.7 - - [01/Nov/2026:00:00:00 +0000] "GET / HTTP/1.1" 502 -')  # minimal valid
    out.append('0.0.0.0 - - [01/Nov/2026:00:00:00 +0000] "" 500 0')                 # empty request
    out.append('255.255.255.255 - - [01/Nov/2026:00:00:00 +0000] "-" 500 0 extra stuff')
    return "\n".join(out)  # note: no trailing newline on the last line


def only_malformed():
    rng = random.Random(13)
    return "\n".join(malformed(rng) for _ in range(40)) + "\n"


def no_errors():
    rng = random.Random(14)
    return "\n".join(line(rng, "10.1.%d.%d" % (i % 3, i), rng.choice([200, 302, 404]))
                     for i in range(60)) + "\n"


def cases(workdir):
    b = lambda s: s.encode()
    return [
        {"name": "sample-top5", "desc": "the sample log, N=5", "args": ["5"], "stdin": b(sample())},
        {"name": "empty", "desc": "empty input", "args": ["5"], "stdin": b""},
        {"name": "only-malformed", "desc": "every line malformed", "args": ["3"], "stdin": b(only_malformed())},
        {"name": "no-5xx", "desc": "valid traffic, no server errors", "args": ["3"], "stdin": b(no_errors())},
        {"name": "ties", "desc": "all counts tied", "args": ["6"], "stdin": b(ties())},
        {"name": "n-zero", "desc": "N=0", "args": ["0"], "stdin": b(ties())},
        {"name": "n-larger", "desc": "N larger than the number of IPs", "args": ["50"], "stdin": b(boundaries())},
        {"name": "boundaries", "desc": "status and field edge cases", "args": ["3"], "stdin": b(boundaries())},
        {"name": "big", "desc": "50k lines, N=10", "args": ["10"],
         "stdin": b(make_log(2026, 50000, 400, p5xx=0.08, p_bad=0.03))},
        {"name": "big-dense", "desc": "20k lines over few IPs, N=4", "args": ["4"],
         "stdin": b(make_log(1109, 20000, 12, p5xx=0.3, p_bad=0.1))},
    ]


if __name__ == "__main__":
    if sys.argv[1:] == ["sample"]:
        sys.stdout.write(sample())
    else:
        sys.exit("usage: gen.py sample")
