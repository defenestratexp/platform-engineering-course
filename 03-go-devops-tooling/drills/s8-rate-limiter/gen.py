"""Test-case generator for s8-rate-limiter.

Each case is a list of driver commands on stdin (see driver.py). verify.sh holds
the sha256 of the expected output for each case, never the output itself.
`python3 gen.py sample` prints the practice scenarios that setup.sh writes.

Rates are powers of two and times are multiples of 1/8 s, so every token count
is exact in binary floating point and no correct implementation can round
differently from another.
"""
import random
import sys


def text(lines):
    return ("\n".join(lines) + "\n").encode()


def sample():
    return text([
        "# 2 tokens/s, bucket of 3. A client fires 5 calls at t=0, then waits.",
        "new 2 3",
        "allow alice", "allow alice", "allow alice", "allow alice", "allow alice",
        "remaining alice",
        "t 0.5", "allow alice", "allow alice",
        "t 10", "remaining alice",
        "allow bob 3", "allow bob",
    ])


def random_case(seed, n):
    rng = random.Random(seed)
    out = []
    t = 0.0
    for _ in range(n):
        r = rng.random()
        if r < 0.03 or not out:
            out.append("new %s %d" % (rng.choice(["0.25", "0.5", "1", "2", "4", "8"]), rng.randint(1, 10)))
            t = 0.0
        elif r < 0.30:
            t += rng.choice([0, 0.125, 0.25, 0.375, 0.5, 1, 1.5, 3, 20])
            out.append("t %s" % repr(t))
        elif r < 0.85:
            key = rng.choice(["svc-a", "svc-b", "svc-c", "10.0.0.7", "10.0.0.8"])
            if rng.random() < 0.2:
                out.append("allow %s %d" % (key, rng.randint(1, 6)))
            else:
                out.append("allow %s" % key)
        else:
            out.append("remaining %s" % rng.choice(["svc-a", "svc-b", "svc-c", "10.0.0.7", "nobody"]))
    return text(out)


def cases(workdir):
    return [
        {"name": "sample", "desc": "the practice scenarios", "args": [], "stdin": sample()},
        {"name": "burst", "desc": "a fresh key gets exactly the burst, then is refused",
         "args": [], "stdin": text(["new 1 4"] + ["allow k"] * 6 + ["remaining k"])},
        {"name": "refill", "desc": "partial refill, and no refill above the burst",
         "args": [], "stdin": text(["new 4 2", "allow k", "allow k", "allow k", "t 0.125", "allow k",
                                     "t 0.25", "allow k", "allow k", "t 0.375", "remaining k",
                                     "t 100", "remaining k", "allow k", "allow k", "allow k"])},
        {"name": "slow-rate", "desc": "fractional rate, fractional tokens don't count",
         "args": [], "stdin": text(["new 0.25 1", "allow k", "t 2", "remaining k", "allow k",
                                     "t 3.875", "allow k", "t 4", "allow k", "allow k"])},
        {"name": "keys", "desc": "every key has its own bucket",
         "args": [], "stdin": text(["new 1 2", "allow a", "allow a", "allow a", "allow b", "remaining b",
                                     "remaining c", "allow c", "allow c", "allow c"])},
        {"name": "cost", "desc": "weighted calls; a refusal spends nothing",
         "args": [], "stdin": text(["new 2 5", "allow k 3", "allow k 3", "remaining k", "allow k 2",
                                     "allow k 6", "t 10", "allow k 6", "allow k 5", "remaining k"])},
        {"name": "remaining-free", "desc": "remaining() never spends a token",
         "args": [], "stdin": text(["new 1 1", "remaining k", "remaining k", "allow k", "remaining k",
                                     "t 0.5", "remaining k", "t 1", "remaining k", "allow k"])},
        {"name": "validation", "desc": "bad rate, burst and cost raise ValueError",
         "args": [], "stdin": text(["bad 0 5", "bad -1 5", "bad 1 0", "bad 2 1", "new 1 3",
                                     "badcost k 0", "badcost k -2", "badcost k 1", "remaining k"])},
        {"name": "random", "desc": "2000 mixed commands", "args": [], "stdin": random_case(8, 2000)},
    ]


if __name__ == "__main__":
    if sys.argv[1:2] == ["sample"]:
        sys.stdout.write(sample().decode())
    else:
        sys.exit("usage: gen.py sample")
