"""Builds the shopcart repo for r1-bisect-run. Deterministic: same hashes on any host."""
import random
import sys

sys.path.insert(0, sys.argv[2])
from gitrepo import Repo  # noqa: E402

DEVS = ["Dana Kim <dana.kim@example.com>", "Sam Ortiz <sam.ortiz@example.com>",
        "Priya Nair <priya.nair@example.com>", "Leo Brandt <leo.brandt@example.com>",
        "Mei Chen <mei.chen@example.com>"]
rng = random.Random(1801)
r = Repo(sys.argv[1], start="2026-09-01 09:00")

PRICING_GOOD = '''from decimal import Decimal, ROUND_HALF_UP

TAX_RATE = Decimal("0.0875")


def round_cents(value):
    """Round a Decimal to whole cents, halves away from zero."""
    return value.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


def line_total(unit_price, qty):
    return round_cents(Decimal(unit_price) * qty)


def cart_total(lines):
    subtotal = sum((line_total(p, q) for p, q in lines), Decimal("0"))
    return round_cents(subtotal + subtotal * TAX_RATE)
'''
PRICING_BAD_HELPER = '''def round_cents(value):
    """Round a Decimal to whole cents."""
    return Decimal(str(round(value, 2)))
'''

r.write(".gitignore", "__pycache__/\n*.pyc\n")
r.write("README.md", "# shopcart\n\nCart pricing and reporting for the storefront.\n")
r.write("build.sh", "#!/bin/sh\n# Byte-compile the package and import it: the CI build step.\n"
        "set -e\npython3 -m compileall -q cart\npython3 -c 'import cart'\n", executable=True)
r.write("cart/__init__.py", "from . import pricing, reports, util  # noqa: F401\n")
r.write("cart/pricing.py", PRICING_GOOD)
r.write("cart/util.py", "CURRENCY = \"USD\"\nMAX_LINES = 200\n")
r.write("cart/reports.py", "def summary(lines):\n    return {\"lines\": len(lines)}\n")
r.write("CHANGELOG.md", "# Changelog\n")
r.commit("Initial import of shopcart", author=DEVS[0])
r.write("docs/notes.md", "# Notes\n")
r.commit("docs: start a notes file", author=DEVS[0])

N, BAD, BROKEN_FROM, BROKEN_TO = 200, 131, 96, 125
FILLER = [
    ("docs", "docs/notes.md", "docs: note {w} behaviour"),
    ("util", "cart/util.py", "util: add {w} constant"),
    ("changelog", "CHANGELOG.md", "changelog: {w}"),
    ("reports", "cart/reports.py", "reports: {w} field in summary"),
    ("pricing-doc", "cart/pricing.py", "pricing: comment on {w}"),
]
WORDS = ["discount", "coupon", "shipping", "refund", "giftcard", "currency", "locale",
         "bundle", "inventory", "loyalty", "invoice", "receipt", "audit", "export"]
for i in range(3, N):
    r.tick(hours=rng.choice([2, 3, 5, 20, 22]))
    who = rng.choice(DEVS)
    if i == 10:
        r.git("tag", "-a", "v1.8", "-m", "release 1.8")
    if i == BROKEN_FROM:
        r.replace("cart/reports.py", "def summary", "from .exporters import csv_rows  # noqa: F401\n\n\ndef summary")
        r.commit("reports: start splitting the exporters out", author=DEVS[3]); continue
    if i == BROKEN_TO:
        r.write("cart/exporters.py", "def csv_rows(lines):\n    return [\",\".join(map(str, l)) for l in lines]\n")
        r.commit("reports: add the exporters module", author=DEVS[3]); continue
    if i == BAD:
        text = r.read("cart/pricing.py")
        start = text.index("def round_cents")
        end = text.index("def line_total")
        r.write("cart/pricing.py", text[:start] + PRICING_BAD_HELPER + "\n\n" + text[end:])
        r.commit("pricing: simplify the rounding helper", author=DEVS[2]); continue
    kind, path, msg = rng.choice(FILLER)
    w = rng.choice(WORDS)
    if kind == "docs":
        try:
            r.append(path, "- %s: see ticket SHOP-%d\n" % (w, 1000 + i))
        except FileNotFoundError:
            r.write(path, "# Notes\n")
    elif kind == "util":
        r.append(path, "%s_%d = %d\n" % (w.upper(), i, rng.randint(1, 99)))
    elif kind == "changelog":
        r.append(path, "- %s tweaks (#%d)\n" % (w, 300 + i))
    elif kind == "reports":
        r.append(path, "\n# %s: reserved for the %s column\n" % (i, w))
    else:
        r.append(path, "\n# Note %d: %s totals go through round_cents().\n" % (i, w))
    r.commit(msg.format(w=w), author=who)

r.write("tests/test_pricing.py", '''import unittest
from decimal import Decimal

from cart.pricing import cart_total, round_cents


class RoundingTest(unittest.TestCase):
    def test_half_cent_rounds_up(self):
        self.assertEqual(round_cents(Decimal("2.675")), Decimal("2.68"))
        self.assertEqual(round_cents(Decimal("0.125")), Decimal("0.13"))

    def test_cart_total(self):
        self.assertEqual(cart_total([("19.99", 3), ("0.125", 1)]), Decimal("65.36"))


if __name__ == "__main__":
    unittest.main()
''')
r.commit("tests: add a rounding regression test (fails: totals are off by a cent)", author=DEVS[1])
