"""The given test driver for s8-rate-limiter. Don't edit it: verify.sh's
hashes were made with this exact driver.

solve.py imports this after defining RateLimiter and calls run(globals()).
Reads one command per line on stdin and prints one result line per command:

    new <rate> <burst>     build a fresh RateLimiter on a fake clock at t=0
    t <seconds>            move the fake clock to <seconds> (never backwards)
    allow <key> [<cost>]   print allow(key) or allow(key, cost)
    remaining <key>        print remaining(key)
    bad <rate> <burst>     constructing RateLimiter(rate, burst) must raise ValueError
    badcost <key> <cost>   allow(key, cost) must raise ValueError
"""
import sys


class FakeClock:
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now


def _num(tok):
    return float(tok) if "." in tok else int(tok)


def run(ns):
    RateLimiter = ns["RateLimiter"]
    clock = FakeClock()
    lim = None
    for raw in sys.stdin:
        parts = raw.split()
        if not parts or parts[0].startswith("#"):
            continue
        cmd, args = parts[0], parts[1:]
        if cmd == "new":
            clock = FakeClock()
            lim = RateLimiter(_num(args[0]), int(args[1]), clock=clock)
            print("new rate=%s burst=%s" % (args[0], args[1]))
        elif cmd == "t":
            clock.now = float(args[0])
            print("t=%s" % args[0])
        elif cmd == "allow":
            res = lim.allow(args[0]) if len(args) == 1 else lim.allow(args[0], int(args[1]))
            if not isinstance(res, bool):
                raise SystemExit("driver: allow() must return a bool, got %r" % (res,))
            print("allow %s -> %s" % (" ".join(args), "yes" if res else "no"))
        elif cmd == "remaining":
            res = lim.remaining(args[0])
            if not isinstance(res, int) or isinstance(res, bool):
                raise SystemExit("driver: remaining() must return an int, got %r" % (res,))
            print("remaining %s -> %d" % (args[0], res))
        elif cmd == "bad":
            try:
                RateLimiter(_num(args[0]), int(args[1]), clock=FakeClock())
                print("bad %s %s -> accepted" % tuple(args))
            except ValueError:
                print("bad %s %s -> ValueError" % tuple(args))
        elif cmd == "badcost":
            try:
                lim.allow(args[0], int(args[1]))
                print("badcost %s %s -> accepted" % tuple(args))
            except ValueError:
                print("badcost %s %s -> ValueError" % tuple(args))
        else:
            raise SystemExit("driver: unknown command %r" % cmd)
