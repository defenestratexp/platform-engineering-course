"""Test-case generator for s4-inventory-drift.

Builds inputs only. verify.sh holds the sha256 of the expected output for each
case, never the output itself. `python3 gen.py sample` prints the practice
input that setup.sh writes.
"""
import random
import sys

CLUSTERS = ["use1-prod", "usw2-prod", "euw1-prod", "use1-stg"]
NAMESPACES = ["checkout", "payments", "search", "ingest", "monitoring", "kube-system", "ml-serving"]
APPS = ["api", "worker", "web", "gateway", "indexer", "exporter", "scheduler", "ray-head", "ray-worker", "proxy"]


def image(rng, app):
    return "registry.example.com/%s:1.%d.%d" % (app, rng.randint(0, 9), rng.randint(0, 20))


def build(desired, running):
    out = ["# cmdb export + kubectl dump, merged by the nightly job", "[desired]"]
    out += ["%s %s %s %s" % row for row in desired]
    out += ["", "[running]"]
    out += ["%s %s %s %s" % row for row in running]
    return ("\n".join(out) + "\n").encode()


def random_case(seed, n_workloads, max_pods):
    rng = random.Random(seed)
    keys, seen = [], set()
    while len(keys) < n_workloads:
        k = (rng.choice(CLUSTERS), rng.choice(NAMESPACES), "%s-%d" % (rng.choice(APPS), rng.randint(1, 400)))
        if k not in seen:
            seen.add(k)
            keys.append(k)
    desired, running = [], []
    want = {}
    for k in keys:
        app = k[2].rsplit("-", 1)[0]
        img = image(rng, app)
        want[k] = img
        desired.append(k + (img,))
        if rng.random() < 0.08:  # duplicate entry from a second repo; last one wins
            img2 = image(rng, app) if rng.random() < 0.5 else img
            want[k] = img2
            desired.append(k + (img2,))
    for k in keys:
        r = rng.random()
        if r < 0.07:
            continue  # missing
        pods = rng.randint(1, max_pods)
        imgs = [want[k]] * pods
        if r < 0.17:  # drifted: some or all pods on another image
            other = image(rng, k[2].rsplit("-", 1)[0])
            if other == want[k]:
                other += "-hotfix"
            cut = rng.randint(0, pods - 1) if rng.random() < 0.5 else 0
            imgs = [want[k]] * cut + [other] * (pods - cut)
        for img in imgs:
            running.append(k + (img,))
    extra = 0
    while extra < max(1, n_workloads // 15):
        k = (rng.choice(CLUSTERS), rng.choice(NAMESPACES), "%s-%d" % (rng.choice(APPS), rng.randint(401, 900)))
        if k in seen:
            continue
        seen.add(k)
        extra += 1
        for _ in range(rng.randint(1, max_pods)):
            running.append(k + (image(rng, k[2].rsplit("-", 1)[0]),))
    rng.shuffle(running)
    return build(desired, running)


def sample():
    return random_case(4, 40, 4)


def edge():
    d = [
        ("use1-prod", "checkout", "api", "reg/api:2.0"),
        ("use1-prod", "checkout", "api", "reg/api:2.1"),        # duplicate, last wins
        ("use1-prod", "checkout", "worker", "reg/worker:1.0"),
        ("usw2-prod", "checkout", "api", "reg/api:2.1"),         # same name, other cluster
        ("use1-prod", "payments", "api", "reg/api:2.1"),         # same name, other namespace
        ("use1-prod", "checkout", "web", "reg/web:3.0"),
        ("use1-prod", "checkout", "worker", "reg/worker:1.0"),   # exact duplicate
        ("use1-stg", "search", "indexer", "reg/indexer:9"),
    ]
    r = [
        ("use1-prod", "checkout", "api", "reg/api:2.1"),
        ("use1-prod", "checkout", "api", "reg/api:2.1"),
        ("use1-prod", "checkout", "worker", "reg/worker:1.0"),
        ("use1-prod", "checkout", "worker", "reg/worker:0.9"),   # half-rolled
        ("usw2-prod", "checkout", "api", "reg/api:2.0"),         # wrong image everywhere
        ("usw2-prod", "checkout", "api", "reg/api:2.0"),
        ("use1-prod", "payments", "api", "reg/api:2.1"),
        ("use1-prod", "payments", "api-canary", "reg/api:2.2"),  # not desired
        ("use1-prod", "checkout", "web", "reg/web:3.0"),
        ("use1-prod", "checkout", "web", "reg/web:10.0"),
        ("use1-prod", "checkout", "web", "reg/web:3.0"),
        ("usw2-prod", "kube-system", "coredns", "reg/coredns:1.11"),
        ("use1-prod", "payments", "api-canary", "reg/api:2.2"),
    ]
    text = build(d, r).decode().replace("[running]\n", "[running]\n# kubectl get pods, one line per pod\n\n")
    return text.encode()


def cases(workdir):
    return [
        {"name": "sample", "desc": "the practice inventory", "args": [], "stdin": sample()},
        {"name": "all-ok", "desc": "everything matches", "args": [],
         "stdin": build([("c", "n", "a", "i:1"), ("c", "n", "b", "i:2")],
                        [("c", "n", "b", "i:2"), ("c", "n", "a", "i:1"), ("c", "n", "a", "i:1")])},
        {"name": "empty-sections", "desc": "both sections empty", "args": [], "stdin": build([], [])},
        {"name": "nothing-running", "desc": "desired only", "args": [],
         "stdin": build([("c", "n", "z", "i:1"), ("c", "n", "a", "i:1"), ("c", "n", "z", "i:2")], [])},
        {"name": "edge", "desc": "duplicates, scoping, mixed images, comments", "args": [], "stdin": edge()},
        {"name": "medium", "desc": "500 workloads", "args": [], "stdin": random_case(77, 500, 5)},
        {"name": "big", "desc": "40k workloads, ~200k pods", "args": [], "stdin": random_case(2026, 40000, 9)},
    ]


if __name__ == "__main__":
    if sys.argv[1:] == ["sample"]:
        sys.stdout.write(sample().decode())
    else:
        sys.exit("usage: gen.py sample")
