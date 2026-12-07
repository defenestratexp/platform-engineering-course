"""Builds the billing repo for r8-blame-and-ranges. Deterministic."""
import random
import sys

sys.path.insert(0, sys.argv[2])
from gitrepo import Repo  # noqa: E402

DEVS = ["Dana Kim <dana.kim@example.com>", "Sam Ortiz <sam.ortiz@example.com>",
        "Priya Nair <priya.nair@example.com>", "Leo Brandt <leo.brandt@example.com>",
        "Mei Chen <mei.chen@example.com>", "Ravi Patel <ravi.patel@example.com>"]
rng = random.Random(881)
r = Repo(sys.argv[1], start="2026-05-04 09:00")

CORE = '''"""Billing core: invoices and fees."""
from decimal import Decimal

RATE=Decimal("0.029")


def invoice_total(lines):
    return sum(Decimal(p)*q for p, q in lines)


def calculate_fee(amount):
    amount=Decimal(amount)
    return (amount*RATE).quantize(Decimal("0.01"))


def describe(amount):
    return "fee on %s" % amount
'''
r.write("billing/__init__.py", "")
r.write("billing/core.py", CORE)
r.write("README.md", "# billing\n")
r.write("CHANGELOG.md", "# Changelog\n")
r.commit("Initial billing service", author=DEVS[4])


def filler(i):
    who = rng.choice(DEVS)
    path = rng.choice(["README.md", "CHANGELOG.md", "billing/core.py"])
    if path == "billing/core.py":
        r.append(path, "\n\n# housekeeping %d\n" % i)
    else:
        r.append(path, "- note %d\n" % i)
    r.commit("%s: housekeeping %d" % (path.split("/")[-1].split(".")[0], i), author=who)


for i in range(1, 150):
    r.tick(hours=rng.choice([4, 20, 23, 27]))
    if i == 48:
        r.replace("billing/core.py", 'RATE=Decimal("0.029")\n', 'RATE=Decimal("0.029")\nFIXED_FEE=Decimal("0.30")\n')
        r.replace("billing/core.py", "return (amount*RATE).quantize", "return (amount*RATE+FIXED_FEE).quantize")
        r.commit("fees: per-transaction charge\n\nFIN-881: match the card network's pricing.", author=DEVS[5])
        continue
    if i == 92:
        r.git("branch", "release/3.2")
        filler(i)
        continue
    if i == 101:
        core = r.read("billing/core.py")
        start, end = core.index("def calculate_fee"), core.index("def describe")
        fn = core[start:end]
        core = core[:start] + core[end:]
        core = core.replace('FIXED_FEE=Decimal("0.30")\n', "")
        core = core.replace('"""Billing core: invoices and fees."""', '"""Billing core: invoices."""\nfrom .fees import calculate_fee  # noqa: F401')
        r.write("billing/core.py", core)
        r.write("billing/fees.py", '"""Fees."""\nfrom decimal import Decimal\n\nfrom .core import RATE\n\nFIXED_FEE=Decimal("0.30")\n\n\n' + fn.rstrip() + "\n")
        r.commit("refactor: move fee logic into billing/fees.py", author=DEVS[3])
        continue
    if i == 131:
        for p in ("billing/core.py", "billing/fees.py"):
            t = r.read(p)
            for a, b in (("RATE=", "RATE = "), ("FIXED_FEE=", "FIXED_FEE = "), ("amount=", "amount = "),
                         ("amount*RATE+FIXED_FEE", "amount * RATE + FIXED_FEE"), ("amount*RATE", "amount * RATE"),
                         ("Decimal(p)*q", "Decimal(p) * q")):
                t = t.replace(a, b)
            r.write(p, t)
        r.commit("style: apply black", author=DEVS[0])
        continue
    filler(i)

# Release branch: four hotfixes; two were also cherry-picked to main.
r.git("checkout", "-q", "release/3.2")
picks = []
for k, (msg, path, line) in enumerate([
        ("hotfix: guard against a negative invoice total", "billing/guards.py", "def non_negative(total):  # %d\n    return max(total, 0)\n"),
        ("hotfix: log invoice ids on failure", "docs/hotfixes.md", "- log invoice ids on failure (%d)\n"),
        ("hotfix: pin decimal context precision", "billing/context.py", "import decimal  # %d\ndecimal.getcontext().prec = 28\n"),
        ("hotfix: 3.2.1 release notes", "RELEASE-3.2.md", "3.2.1 notes %d\n")]):
    r.tick(hours=6)
    r.write(path, line % k)
    c = r.commit(msg, author=DEVS[1])
    if k in (0, 1):
        picks.append(c)
r.git("checkout", "-q", "main")
for c in picks:
    r.tick(hours=1)
    r.git("cherry-pick", "-x", c, author=DEVS[1])
