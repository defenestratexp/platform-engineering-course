"""Test-case generator for s5-retry-decorators.

Each case is a list of driver commands on stdin (see driver.py). verify.sh holds
the sha256 of the expected output for each case, never the output itself.
`python3 gen.py sample` prints the practice scenarios that setup.sh writes.
"""
import random
import sys


def text(lines):
    return ("\n".join(lines) + "\n").encode()


def sample():
    return text(["# practice scenarios: try these first",
                 "flaky 0 3 transient", "flaky 2 3 transient", "flaky 3 3 transient",
                 "memo 1 2 3", "memo 1 2 3", "names"])


def cases(workdir):
    rng = random.Random(55)
    sweep = ["flaky %d %d %s" % (f, a, k) for f in range(0, 6) for a in range(1, 6) for k in ("transient", "fatal")]
    memo_mix = ["memo 1 2", "memo 1 2", "memo 2 1", "memo (1,2)", "memo (1,2)", "memo [1,2]", "memo [1,2]",
                "memo a=1 b=2", "memo b=2 a=1", "memo 3 c=[4,5]", "memo 3 c=[4,5]", "memo 1 a=2", "memo 1 b=2",
                "memo boom", "memo boom", "memo", "memo"]
    rand = []
    for _ in range(300):
        r = rng.random()
        if r < 0.4:
            rand.append("flaky %d %d %s" % (rng.randint(0, 6), rng.randint(1, 6), rng.choice(["transient", "fatal"])))
        else:
            toks = [str(rng.randint(0, 4)) for _ in range(rng.randint(0, 3))]
            if rng.random() < 0.3:
                toks.append("%s=%d" % (rng.choice("xyz"), rng.randint(0, 3)))
            if rng.random() < 0.15:
                toks.append("[%d,%d]" % (rng.randint(0, 3), rng.randint(0, 3)))
            rand.append("memo " + " ".join(toks))
    return [
        {"name": "sample", "desc": "the practice scenarios", "args": [], "stdin": sample()},
        {"name": "retry-basics", "desc": "succeed first try, after retries, out of attempts",
         "args": [], "stdin": text(["flaky 0 1 transient", "flaky 1 2 transient", "flaky 2 2 transient",
                                     "flaky 4 5 transient"])},
        {"name": "retry-fatal", "desc": "exceptions not in the list are not retried",
         "args": [], "stdin": text(["flaky 1 5 fatal", "flaky 0 5 fatal"])},
        {"name": "retry-backoff", "desc": "backoff doubles, never sleeps after the last try",
         "args": [], "stdin": text(["flaky 5 6 transient", "flaky 9 6 transient", "multi"])},
        {"name": "retry-bad", "desc": "attempts below 1 rejected at decoration time",
         "args": [], "stdin": text(["retry-bad 0", "retry-bad -3", "retry-bad 1"])},
        {"name": "wraps", "desc": "names and docstrings survive, stacked too", "args": [], "stdin": text(["names"])},
        {"name": "memo-keys", "desc": "positional, keyword order, unhashable, exceptions",
         "args": [], "stdin": text(memo_mix)},
        {"name": "sweep", "desc": "every fails/attempts/kind combination", "args": [], "stdin": text(sweep)},
        {"name": "random", "desc": "300 mixed commands", "args": [], "stdin": text(rand)},
    ]


if __name__ == "__main__":
    if sys.argv[1:] == ["sample"]:
        sys.stdout.write(sample().decode())
    else:
        sys.exit("usage: gen.py sample")
