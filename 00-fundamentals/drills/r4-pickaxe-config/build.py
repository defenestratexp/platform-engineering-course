"""Builds the checkout-svc repo for r4-pickaxe-config. Deterministic."""
import random
import sys

sys.path.insert(0, sys.argv[2])
from gitrepo import Repo  # noqa: E402

DEVS = ["Dana Kim <dana.kim@example.com>", "Sam Ortiz <sam.ortiz@example.com>",
        "Priya Nair <priya.nair@example.com>", "Leo Brandt <leo.brandt@example.com>",
        "Mei Chen <mei.chen@example.com>", "Ravi Patel <ravi.patel@example.com>"]
rng = random.Random(5512)
r = Repo(sys.argv[1], start="2026-06-01 09:00")

PAY = """service: checkout
gateway:
  provider: stripe
  timeout_ms: 3000
  retries: 2
  region: us-east-1
fraud:
  provider: sift
  timeout_ms: 800
"""
SEARCH = """service: search
backend:
  timeout_ms: 30000
  max_results: 50
"""
r.write("config/payments.yaml", PAY)
r.write("config/search.yaml", SEARCH)
r.write("src/checkout.py", "import yaml\n\nCONFIG = yaml.safe_load(open('config/payments.yaml'))\n")
r.write("README.md", "# checkout-svc\n")
r.commit("Initial checkout service", author=DEVS[4])

KNOBS = [("config/payments.yaml", "  retries: ", [2, 3]),
         ("config/payments.yaml", "  timeout_ms: 800", None),
         ("config/search.yaml", "  max_results: ", [50, 100, 25])]
for i in range(1, 250):
    r.tick(hours=rng.choice([3, 6, 21, 26]))
    who = rng.choice(DEVS)
    if i == 61:
        r.replace("config/payments.yaml", "timeout_ms: 3000", "timeout_ms: 5000")
        r.commit("gateway: raise timeout for EU card latency\n\nPAY-2210: EU issuers are slow on 3DS.",
                 author=DEVS[2]); continue
    if i == 143:
        r.replace("config/payments.yaml", "timeout_ms: 5000", "timeout_ms: 30000")
        r.replace("config/payments.yaml", "retries: 2", "retries: 0") if "retries: 2" in r.read("config/payments.yaml") else None
        r.commit("config: tidy gateway settings\n\nRaised after INC-5512 so slow issuers stop failing checkout.\nRetries off while we investigate double charges.",
                 author=DEVS[5]); continue
    if i == 207:
        text = r.read("config/payments.yaml").replace("\n  ", "\n    ")
        r.write("config/payments.yaml", "# Formatted with yamlfmt (indent: 4)\n" + text)
        text = r.read("config/search.yaml").replace("\n  ", "\n    ")
        r.write("config/search.yaml", "# Formatted with yamlfmt (indent: 4)\n" + text)
        r.commit("style: run yamlfmt over config/", author=DEVS[3]); continue
    kind = rng.random()
    if kind < 0.15:
        path = "config/search.yaml"
        text = r.read(path)
        for v in (50, 100, 25):
            if "max_results: %d" % v in text:
                nv = rng.choice([x for x in (50, 100, 25) if x != v])
                r.write(path, text.replace("max_results: %d" % v, "max_results: %d" % nv))
                break
        r.commit("search: max_results tuning", author=who)
    elif kind < 0.22:
        path = "config/payments.yaml"
        text = r.read(path)
        old = "timeout_ms: 800" if "timeout_ms: 800" in text else "timeout_ms: 600"
        new = "timeout_ms: 600" if old.endswith("800") else "timeout_ms: 800"
        r.write(path, text.replace(old, new))
        r.commit("fraud: timeout tuning", author=who)
    else:
        r.append("src/checkout.py", "\n# change %d: %s\n" % (i, rng.choice(["logging", "metrics", "cleanup", "typing"])))
        r.commit("checkout: %s" % rng.choice(["add metrics", "tidy imports", "log cart id", "type hints"]), author=who)
