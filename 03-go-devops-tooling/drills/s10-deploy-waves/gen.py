"""Test-case generator for s10-deploy-waves.

Builds inputs only. verify.sh holds the sha256 of the expected output (plus the
exit code) for each case, never the output itself. `python3 gen.py sample`
prints the practice dependency list that setup.sh writes.
"""
import random
import sys


def text(lines):
    return ("\n".join(lines) + "\n").encode()


SAMPLE = [
    "# service: the services it needs deployed first",
    "postgres:",
    "redis:",
    "vault:",
    "auth: postgres vault",
    "catalog: postgres redis",
    "cart: redis auth",
    "checkout: cart catalog auth",
    "gateway: auth",
    "",
    "# frontend is declared twice; both lines count",
    "frontend: gateway",
    "frontend: checkout",
]


def random_dag(seed, n, max_deps, layers):
    rng = random.Random(seed)
    names = ["svc-%05d" % i for i in range(n)]
    rng.shuffle(names)
    layer_of = {name: min(layers - 1, i * layers // n) for i, name in enumerate(names)}
    by_layer = {}
    for name, l in layer_of.items():
        by_layer.setdefault(l, []).append(name)
    lines = []
    for name in names:
        l = layer_of[name]
        ds = set()
        if l > 0:
            ds.add(rng.choice(by_layer[l - 1]))  # keeps it on its layer
            for _ in range(rng.randint(0, max_deps - 1)):
                ds.add(rng.choice(by_layer[rng.randint(0, l - 1)]))
        lines.append("%s: %s" % (name, " ".join(sorted(ds))) if ds else "%s:" % name)
    rng.shuffle(lines)
    return lines


def cases(workdir):
    chain = ["s%d: s%d" % (i, i - 1) for i in range(3000, 0, -1)] + ["s0:"]
    with_cycle = random_dag(5, 60, 3, 6) + ["loop-a: loop-b svc-00001", "loop-b: loop-c", "loop-c: loop-a",
                                            "after-loop: loop-c", "selfish: selfish"]
    unknown = SAMPLE + ["search: catalog elastic", "billing: postgres kafka ledger", "ledger:"]
    return [
        {"name": "sample", "desc": "the practice list", "exit_code": True, "args": [], "stdin": text(SAMPLE)},
        {"name": "empty", "desc": "no services at all", "exit_code": True, "args": [], "stdin": b"# nothing yet\n"},
        {"name": "independent", "desc": "nothing depends on anything", "exit_code": True, "args": [],
         "stdin": text(["zeta:", "Alpha:", "alpha:", "beta:"])},
        {"name": "whitespace", "desc": "extra spaces, tabs, duplicate deps", "exit_code": True, "args": [],
         "stdin": text(["  api :  db\tcache  db ", "db:", "cache :", "api: cache", "web:api"])},
        {"name": "cycle", "desc": "a cycle, a self-loop, and what they block: exit 1", "exit_code": True,
         "args": [], "stdin": text(with_cycle)},
        {"name": "unknown", "desc": "dependencies nobody declared: exit 2", "exit_code": True, "args": [],
         "stdin": text(unknown)},
        {"name": "random", "desc": "300 services, 12 layers", "exit_code": True, "args": [],
         "stdin": text(random_dag(9, 300, 4, 12))},
        {"name": "chain", "desc": "a 3,000-deep chain, 10 s limit", "exit_code": True, "args": [],
         "stdin": text(chain)},
        {"name": "big", "desc": "30k services, 1,500 waves, 10 s limit", "exit_code": True, "args": [],
         "stdin": text(random_dag(2026, 30000, 5, 1500))},
    ]


if __name__ == "__main__":
    if sys.argv[1:2] == ["sample"]:
        sys.stdout.write(text(SAMPLE).decode())
    else:
        sys.exit("usage: gen.py sample")
