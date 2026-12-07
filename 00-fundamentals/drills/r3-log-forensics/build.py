"""Builds the payments repo for r3-log-forensics. Deterministic."""
import random
import sys
from datetime import timedelta

sys.path.insert(0, sys.argv[2])
from gitrepo import Repo  # noqa: E402

SAM = "Sam Ortiz <sam.ortiz@example.com>"
DANA = "Dana Kim <dana.kim@example.com>"
DKIM = "dkim <dkim@dana-laptop.local>"
PRIYA = "Priya Nair <priya.nair@example.com>"
LEO = "Leo Brandt <leo.brandt@example.com>"
MEI = "Mei Chen <mei.chen@example.com>"
rng = random.Random(4127)
r = Repo(sys.argv[1], start="2026-10-26 08:30")

FILES = ["src/payments/charge.py", "src/payments/refund.py", "src/payments/ledger.py",
         "src/api/routes.py", "src/api/schemas.py", "config/settings.yaml",
         "tests/test_charge.py", "tests/test_refund.py", "docs/api.md"]
for f in FILES:
    r.write(f, "# %s\n" % f)
r.write(".mailmap", "Dana Kim <dana.kim@example.com> dkim <dkim@dana-laptop.local>\n")
r.write("README.md", "# payments\n")
r.commit("Initial payments service", author=MEI, tick_minutes=0)

WIN_START, WIN_END = "2026-11-16", "2026-11-20"
quota = [SAM] * 18 + [DANA] * 12 + [DKIM] * 10 + [PRIYA] * 14 + [LEO] * 9 + [MEI] * 7
rng.shuffle(quota)
VERBS = ["handle", "validate", "log", "retry", "cache", "normalise", "guard", "simplify"]
NOUNS = ["currency", "idempotency key", "card token", "webhook", "refund window",
         "3DS result", "settlement batch", "chargeback"]
pr = 900
counter = 0


def one_commit(author, in_window):
    global counter
    counter += 1
    if in_window and counter % 3 == 0:
        path = "src/payments/charge.py"
    else:
        path = rng.choice(FILES)
    n = rng.randint(1, 6)
    r.append(path, "".join("line %d.%d\n" % (counter, k) for k in range(n)))
    msg = "%s: %s %s" % (path.split("/")[-1].split(".")[0], rng.choice(VERBS), rng.choice(NOUNS))
    t = rng.random()
    if in_window and t < 0.15:
        msg = msg + " (PAY-4127)"
    elif in_window and t < 0.30:
        msg = msg + "\n\nPart of PAY-4127: the duplicate-charge fix."
    elif t < 0.36:
        msg = msg + "\n\nSee PAY-4172."
    r.commit(msg, author=author, tick_minutes=0)


day = r.when.replace(hour=0, minute=0)
end = r.when.replace(year=2026, month=11, day=24)
backfill_done = False
while day <= end:
    if day.weekday() < 5:
        ds = day.strftime("%Y-%m-%d")
        in_window = WIN_START <= ds <= WIN_END
        if in_window:
            todays = [quota.pop() for _ in range(14)]
        else:
            todays = [rng.choice([SAM, DANA, DKIM, PRIYA, LEO, MEI]) for _ in range(rng.randint(8, 14))]
        r.when = day + timedelta(hours=9)
        i = 0
        while i < len(todays):
            r.tick(minutes=rng.randint(10, 35))
            if rng.random() < 0.25 and i + 2 <= len(todays):
                pr += 1
                branch = "pr-%d" % pr
                r.git("checkout", "-q", "-b", branch)
                for a in todays[i:i + 2]:
                    r.tick(minutes=rng.randint(5, 20))
                    one_commit(a, in_window)
                r.git("checkout", "-q", "main")
                r.merge(branch, "Merge pull request #%d from %s" % (pr, branch), author=MEI,
                        tick_minutes=rng.randint(5, 15))
                r.git("branch", "-q", "-d", branch)
                i += 2
            else:
                one_commit(todays[i], in_window)
                i += 1
            if in_window and ds == "2026-11-18" and not backfill_done and i >= 6:
                r.tick(minutes=7)
                r.write("migrations/0042_backfill_refunds.sql",
                        "".join("INSERT INTO refund_backfill VALUES (%d, 'PAY-%d');\n" % (k, k)
                                for k in range(420)))
                r.commit("migrations: backfill refund rows", author=PRIYA, tick_minutes=0)
                backfill_done = True
        assert r.when.hour < 19, r.when
    day += timedelta(days=1)
