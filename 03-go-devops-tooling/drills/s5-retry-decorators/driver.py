"""The given test driver for s5-retry-decorators. Don't edit it: verify.sh's
hashes were made with this exact driver.

solve.py imports this after defining its decorators and calls run(globals()).
Reads one command per line on stdin and prints one result line per command.
"""
import sys


class TransientError(Exception):
    pass


class FatalError(Exception):
    pass


def _fmt_exc(exc):
    return "raised %s(%s)" % (type(exc).__name__, exc)


def _flaky(ns, fails, attempts, kind):
    count_calls, retry = ns["count_calls"], ns["retry"]
    sleeps = []
    state = {"n": 0}
    err = TransientError if kind == "transient" else FatalError

    def fetch_config():
        """Fetch config from the flaky endpoint."""
        state["n"] += 1
        if state["n"] <= fails:
            raise err("attempt %d" % state["n"])
        return "config-v42"

    inner = count_calls(fetch_config)
    outer = retry(attempts, exceptions=(TransientError,), base_delay=0.5, sleep=sleeps.append)(inner)
    try:
        result = "ok " + str(outer())
    except (TransientError, FatalError) as exc:
        result = _fmt_exc(exc)
    return "flaky fails=%d attempts=%d kind=%s -> %s calls=%d sleeps=%s" % (
        fails, attempts, kind, result, inner.calls, ",".join(str(s) for s in sleeps) or "-")


def _multi(ns):
    """retry with a tuple of two exception types and a non-default delay."""
    retry = ns["retry"]
    sleeps, seen = [], []
    seq = [KeyError("k"), TimeoutError("t"), KeyError("k2"), "done"]

    @retry(5, exceptions=(KeyError, TimeoutError), base_delay=0.25, sleep=sleeps.append)
    def lookup(x, y=1):
        seen.append((x, y))
        item = seq[len(seen) - 1]
        if isinstance(item, Exception):
            raise item
        return "%s:%d:%d" % (item, x, y)

    return "multi -> %s args=%s sleeps=%s" % (lookup(7, y=3), sorted(set(seen)), ",".join(map(str, sleeps)))


def _memo_fn(ns):
    count_calls, memoize = ns["count_calls"], ns["memoize"]

    def total(*args, **kwargs):
        """Add up numbers; lists and tuples count by length."""
        if "boom" in args:
            raise RuntimeError("boom")
        vals = list(args) + [kwargs[k] for k in sorted(kwargs)]
        return sum(len(v) if isinstance(v, (list, tuple)) else v for v in vals)

    inner = count_calls(total)
    return inner, memoize(inner)


def _parse(tok):
    if tok.startswith("["):
        return [int(x) for x in tok.strip("[]").split(",") if x]
    if tok.startswith("(") and tok.endswith(")"):
        return tuple(int(x) for x in tok.strip("()").split(",") if x)
    if tok == "boom":
        return tok
    return int(tok)


def _names(ns):
    count_calls, retry, memoize = ns["count_calls"], ns["retry"], ns["memoize"]

    def health_check():
        """Return True when the service answers."""
        return True

    out = []
    for label, fn in (("count_calls", count_calls(health_check)),
                      ("retry", retry(2, sleep=lambda s: None)(health_check)),
                      ("memoize", memoize(health_check)),
                      ("stacked", memoize(retry(3, sleep=lambda s: None)(count_calls(health_check))))):
        out.append("%s=%s/%s/%s" % (label, fn.__name__, (fn.__doc__ or "").strip(), fn()))
    return "names " + " ".join(out)


def run(ns):
    memo_inner = memo = None
    for raw in sys.stdin:
        parts = raw.split()
        if not parts or parts[0].startswith("#"):
            continue
        cmd = parts[0]
        if cmd == "flaky":
            print(_flaky(ns, int(parts[1]), int(parts[2]), parts[3]))
        elif cmd == "multi":
            print(_multi(ns))
        elif cmd == "retry-bad":
            try:
                ns["retry"](int(parts[1]))
                print("retry-bad %s -> accepted" % parts[1])
            except ValueError:
                print("retry-bad %s -> ValueError" % parts[1])
        elif cmd == "memo":
            if memo is None:
                memo_inner, memo = _memo_fn(ns)
            args, kwargs = [], {}
            for tok in parts[1:]:
                if "=" in tok:
                    k, v = tok.split("=", 1)
                    kwargs[k] = _parse(v)
                else:
                    args.append(_parse(tok))
            try:
                result = memo(*args, **kwargs)
            except RuntimeError as exc:
                result = _fmt_exc(exc)
            print("memo %s -> %s underlying_calls=%d" % (" ".join(parts[1:]) or "(none)", result, memo_inner.calls))
        elif cmd == "names":
            print(_names(ns))
        else:
            raise SystemExit("driver: unknown command %r" % cmd)
