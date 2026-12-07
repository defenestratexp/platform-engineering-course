"""Test-case generator for s9-config-diff.

Writes each case's two JSON documents under the verify workdir and passes their
paths as arguments. verify.sh holds the sha256 of the expected output (plus the
exit code) for each case, never the output itself.
`python3 gen.py sample <dir>` writes the practice pair into <dir>.
"""
import copy
import json
import os
import random
import sys

SAMPLE_OLD = {
    "service": "checkout",
    "replicas": 3,
    "image": {"repo": "registry.example.com/checkout", "tag": "2.3.1"},
    "env": {"LOG_LEVEL": "info", "DB_POOL": 10, "FEATURE_X": False},
    "ports": [8080, 9090],
    "probes": {"readiness": {"path": "/ready", "period": 5}, "liveness": {"path": "/healthz", "period": 10}},
    "owners": ["payments", "sre"],
}
SAMPLE_NEW = {
    "service": "checkout",
    "replicas": 4,
    "image": {"repo": "registry.example.com/checkout", "tag": "2.4.0"},
    "env": {"LOG_LEVEL": "debug", "DB_POOL": 10, "FEATURE_X": True, "TRACE_SAMPLE": 0.1},
    "ports": [8080],
    "probes": {"readiness": {"path": "/ready", "period": 5}, "startup": {"path": "/healthz", "failures": 30}},
    "owners": ["payments", "sre"],
}


def write(workdir, name, old, new, raw=False):
    paths = []
    for side, doc in (("old", old), ("new", new)):
        p = os.path.join(workdir, "%s.%s.json" % (name, side))
        with open(p, "w") as fh:
            fh.write(doc if raw else json.dumps(doc, indent=2))
        paths.append(p)
    return paths


def rand_value(rng, depth):
    r = rng.random()
    if depth < 3 and r < 0.25:
        return {"k%d" % rng.randint(0, 9): rand_value(rng, depth + 1) for _ in range(rng.randint(0, 4))}
    if depth < 3 and r < 0.4:
        return [rand_value(rng, depth + 1) for _ in range(rng.randint(0, 4))]
    return rng.choice([rng.randint(0, 5), rng.choice(["a", "b", "on", "off", "1"]), True, False, None, 1.5])


def mutate(rng, v, depth=0):
    if isinstance(v, dict):
        out = {}
        for k, x in v.items():
            r = rng.random()
            if r < 0.08:
                continue
            out[k] = mutate(rng, x, depth + 1) if r < 0.8 else rand_value(rng, depth + 1)
        if rng.random() < 0.15:
            out["n%d" % rng.randint(0, 9)] = rand_value(rng, depth + 1)
        return out
    if isinstance(v, list):
        out = [mutate(rng, x, depth + 1) for x in v]
        if out and rng.random() < 0.2:
            out.pop()
        if rng.random() < 0.2:
            out.append(rand_value(rng, depth + 1))
        return out
    return v if rng.random() < 0.85 else rand_value(rng, depth)


def random_pair(seed, n):
    rng = random.Random(seed)
    old = {"svc%03d" % i: rand_value(rng, 0) for i in range(n)}
    return old, mutate(rng, copy.deepcopy(old))


def cases(workdir):
    edge_old = {
        "enabled": 1, "debug": False, "retries": 3, "timeout": 1.0, "note": None,
        "limits": {"cpu": "500m", "memory": "256Mi"},
        "hosts": [{"name": "a", "port": 80}, {"name": "b", "port": 80}],
        "matrix": [[1, 2], [3, 4]],
        "tags": ["x", "y"], "gone": {"deep": {"er": 1}}, "Zeta": 1, "alpha": 1,
        "empty": {}, "nothing": [],
    }
    edge_new = {
        "enabled": True,                         # 1 -> true is a change: true is not 1
        "debug": 0,                              # and false is not 0
        "retries": "3",                          # number -> string
        "timeout": 1,                            # 1.0 and 1 are the same number: no change
        "limits": "unlimited",                   # object -> scalar: one change, not two removals
        "hosts": [{"name": "a", "port": 8080}, {"name": "b", "port": 80}, {"name": "c", "port": 80}],
        "matrix": [[1, 2], [3, 5, 6]],
        "tags": {"x": True},                     # list -> object
        "Zeta": 2, "alpha": 2,                 # "Z" sorts before "a"
        "fresh": {"deep": {"er": [1, 2]}},       # a whole new subtree: one line
        "empty": {"now": "full"}, "nothing": [None],
    }                                            # note (null) removed; gone removed as a subtree
    sm_old, sm_new = random_pair(31, 40)
    big_old, big_new = random_pair(2026, 20000)
    same = {"a": {"b": [1, {"c": None}]}, "d": "e"}
    return [
        {"name": "sample", "desc": "the practice pair", "exit_code": True,
         "args": write(workdir, "sample", SAMPLE_OLD, SAMPLE_NEW)},
        {"name": "identical", "desc": "no differences: exit 0", "exit_code": True,
         "args": write(workdir, "identical", same, copy.deepcopy(same))},
        {"name": "empty", "desc": "{} against {}", "exit_code": True, "args": write(workdir, "empty", {}, {})},
        {"name": "from-empty", "desc": "everything added", "exit_code": True,
         "args": write(workdir, "from-empty", {}, SAMPLE_OLD)},
        {"name": "edge", "desc": "type changes, bool vs int, lists, subtrees, ordering", "exit_code": True,
         "args": write(workdir, "edge", edge_old, edge_new)},
        {"name": "bad-json", "desc": "an unparseable file: exit 2, nothing on stdout", "exit_code": True,
         "args": write(workdir, "bad-json", '{"a": 1}', '{"a": 1,', raw=True)},
        {"name": "not-object", "desc": "top level is a list: exit 2", "exit_code": True,
         "args": write(workdir, "not-object", '{"a": 1}', '[1, 2]', raw=True)},
        {"name": "random", "desc": "40 random nested services", "exit_code": True,
         "args": write(workdir, "random", sm_old, sm_new)},
        {"name": "big", "desc": "20k services, 10 s limit", "exit_code": True,
         "args": write(workdir, "big", big_old, big_new)},
    ]


if __name__ == "__main__":
    if sys.argv[1:2] == ["sample"] and len(sys.argv) == 3:
        write(sys.argv[2], "sample", SAMPLE_OLD, SAMPLE_NEW)
        os.replace(os.path.join(sys.argv[2], "sample.old.json"), os.path.join(sys.argv[2], "old.json"))
        os.replace(os.path.join(sys.argv[2], "sample.new.json"), os.path.join(sys.argv[2], "new.json"))
    else:
        sys.exit("usage: gen.py sample <dir>")
