"""Test-case generator for s2-pod-health-report.

Builds `kubectl get pods -A -o json`-shaped inputs only. verify.sh holds the
sha256 of the expected output for each case, never the output itself.
`python3 gen.py sample` prints the practice input that setup.sh writes.
"""
import json
import random
import sys

NAMESPACES = ["checkout", "payments", "kube-system", "monitoring", "search", "ingress-nginx", "batch"]
APPS = ["api", "worker", "web", "redis", "proxy", "exporter", "scheduler", "indexer"]


def suffix(rng, n):
    return "".join(rng.choice("bcdfghjklmnpqrstvwxz2456789") for _ in range(n))


def pod(name, ns, containers, phase="Running", ready_cond="True", statuses=None, init_statuses=None,
        node="k3d-practice-agent-0"):
    """statuses: list of (name, ready, restartCount) or None for 'no containerStatuses yet'."""
    p = {
        "apiVersion": "v1", "kind": "Pod",
        "metadata": {"name": name, "namespace": ns, "uid": "%s-%s" % (ns, name),
                     "labels": {"app.kubernetes.io/name": name.rsplit("-", 2)[0]}},
        "spec": {"containers": [{"name": c, "image": "registry.example.com/%s:1.4.2" % c} for c in containers],
                 "nodeName": node},
        "status": {"phase": phase},
    }
    if ready_cond is not None:
        p["status"]["conditions"] = [
            {"type": "Initialized", "status": "True"},
            {"type": "Ready", "status": ready_cond},
            {"type": "ContainersReady", "status": ready_cond},
            {"type": "PodScheduled", "status": "True"},
        ]
    if statuses is not None:
        p["status"]["containerStatuses"] = [
            {"name": c, "ready": r, "restartCount": n, "image": "x", "imageID": "", "started": r,
             "state": {"running": {"startedAt": "2026-11-05T08:00:00Z"}} if r else
                      {"waiting": {"reason": "CrashLoopBackOff"}}}
            for c, r, n in statuses]
    if init_statuses is not None:
        p["status"]["initContainerStatuses"] = [
            {"name": c, "ready": True, "restartCount": n, "image": "x", "imageID": ""} for c, n in init_statuses]
    return p


def podlist(items):
    return json.dumps({"apiVersion": "v1", "kind": "List", "items": items,
                       "metadata": {"resourceVersion": ""}}, indent=2).encode() + b"\n"


def random_pods(seed, count, namespaces):
    rng = random.Random(seed)
    items, used = [], set()
    for _ in range(count):
        ns = rng.choice(namespaces)
        app = rng.choice(APPS)
        name = "%s-%s-%s" % (app, suffix(rng, 9), suffix(rng, 5))
        if (ns, name) in used:
            continue
        used.add((ns, name))
        ncont = rng.choice([1, 1, 1, 2, 2, 3])
        conts = [app] + ["sidecar-%d" % i for i in range(1, ncont)]
        r = rng.random()
        if r < 0.06:  # Pending, nothing started yet
            items.append(pod(name, ns, conts, phase="Pending", ready_cond=rng.choice([None, "False"]), statuses=None))
            continue
        if r < 0.12:  # finished Job pod
            items.append(pod(name, ns, conts, phase="Succeeded", ready_cond="False",
                             statuses=[(c, False, rng.choice([0, 0, 2])) for c in conts]))
            continue
        if r < 0.15:
            items.append(pod(name, ns, conts, phase="Failed", ready_cond="False",
                             statuses=[(c, False, rng.choice([0, 1, 7])) for c in conts]))
            continue
        statuses = []
        for c in conts:
            ready = rng.random() > 0.12
            restarts = rng.choice([0] * 12 + [1, 2, 3, 4, 5, 6, 11, 38, 112])
            statuses.append((c, ready, restarts))
        cond = "True" if all(s[1] for s in statuses) else "False"
        if rng.random() < 0.04:  # readiness gate not met: containers ready, pod not
            statuses = [(c, True, n) for c, _, n in statuses]
            cond = "False"
        init = [("migrate", rng.choice([0, 0, 0, 9]))] if rng.random() < 0.2 else None
        items.append(pod(name, ns, conts, ready_cond=cond, statuses=statuses, init_statuses=init))
    return items


def sample():
    return podlist(random_pods(5, 40, NAMESPACES[:5]))


def edge_items():
    return [
        # ties on restart count: name order decides
        pod("api-9", "edge", ["api"], statuses=[("api", True, 4)]),
        pod("api-10", "edge", ["api"], statuses=[("api", True, 4)]),
        pod("api1", "edge", ["api"], statuses=[("api", True, 4)]),
        pod("api-1", "edge", ["api"], statuses=[("api", True, 4)]),
        # exactly at the threshold: not flagged on restarts
        pod("at-threshold", "edge", ["api"], statuses=[("api", True, 3)]),
        # restarts split across containers: the SUM crosses the threshold
        pod("split-restarts", "edge", ["api", "proxy"], statuses=[("api", True, 2), ("proxy", True, 2)]),
        # init container restarts do not count
        pod("init-noise", "edge", ["api"], statuses=[("api", True, 0)], init_statuses=[("migrate", 50)]),
        # every container ready, but the pod's Ready condition is False (readiness gate)
        pod("gated", "edge", ["api", "proxy"], ready_cond="False", statuses=[("api", True, 0), ("proxy", True, 0)]),
        # no conditions and no statuses at all
        pod("brand-new", "edge", ["api", "proxy"], phase="Pending", ready_cond=None, statuses=None),
        # Succeeded: ignored entirely, even with restarts
        pod("job-done", "edge", ["run"], phase="Succeeded", ready_cond="False", statuses=[("run", False, 9)]),
        # Failed: counts, not ready
        pod("job-failed", "edge", ["run"], phase="Failed", ready_cond="False", statuses=[("run", False, 0)]),
        # both flags
        pod("crashy", "edge", ["api"], ready_cond="False", statuses=[("api", False, 41)]),
        # namespace sorting: plain byte order, so edge < edge-b < edge2
        pod("broken", "edge2", ["api"], ready_cond="False", statuses=[("api", False, 0)]),
        pod("broken", "edge-b", ["api"], ready_cond="False", statuses=[("api", False, 0)]),
        pod("broken", "a-first", ["api"], ready_cond="False", statuses=[("api", False, 0)]),
        # healthy namespace: omitted from the output
        pod("fine", "quiet", ["api"], statuses=[("api", True, 1)]),
    ]


def cases(workdir):
    return [
        {"name": "sample-n3", "desc": "the sample pod list, N=3", "args": ["3"], "stdin": sample()},
        {"name": "empty-list", "desc": "no pods at all", "args": ["3"], "stdin": podlist([])},
        {"name": "all-healthy", "desc": "nothing to report", "args": ["5"],
         "stdin": podlist([pod("api-%d" % i, "shop", ["api"], statuses=[("api", True, i)]) for i in range(5)])},
        {"name": "edge-n3", "desc": "ties, sums, gates, phases, N=3", "args": ["3"], "stdin": podlist(edge_items())},
        {"name": "edge-n0", "desc": "same pods, N=0", "args": ["0"], "stdin": podlist(edge_items())},
        {"name": "big-n5", "desc": "2000 pods, N=5", "args": ["5"], "stdin": podlist(random_pods(2026, 2000, NAMESPACES))},
        {"name": "big-n100", "desc": "2000 pods, N=100", "args": ["100"], "stdin": podlist(random_pods(1110, 2000, NAMESPACES))},
    ]


if __name__ == "__main__":
    if sys.argv[1:] == ["sample"]:
        sys.stdout.write(sample().decode())
    else:
        sys.exit("usage: gen.py sample")
