"""Delete Succeeded and Failed pods older than a minimum age.

Configuration comes from the environment, so a CronJob can set it:

    PODREAPER_NAMESPACE          namespace to clean (default: the pod's own namespace)
    PODREAPER_MIN_AGE_SECONDS    only pods finished at least this long ago (default 3600)

Pods labelled podreaper.example.com/keep=true are never deleted.
"""
import os, sys
import json
import argparse
import logging
from datetime import datetime, timedelta, timezone
from dataclasses import dataclass

__version__ = "0.9.2"

log = logging.getLogger("podreaper")

KEEP_LABEL = "podreaper.example.com/keep"
NS_FILE = "/var/run/secrets/kubernetes.io/serviceaccount/namespace"


@dataclass(frozen=True)
class PodInfo:
    name: str
    phase: str
    finished: datetime
    keep: bool


def select(pods, now, min_age):
    out = []
    for p in pods:
        if p.keep or p.phase not in ("Succeeded", "Failed") or p.finished is None:
            continue
        if now - p.finished >= min_age:
            out.append(p.name)
    return sorted(out)


def namespace():
    ns = os.environ.get("PODREAPER_NAMESPACE")
    if ns:
        return ns
    try:
        return open(NS_FILE).read().strip()
    except:
        return "default"


def pod_info(pod):
    labels = pod.metadata.labels or {}
    finished = None
    for cs in pod.status.container_statuses or []:
        t = cs.state.terminated.finished_at if cs.state.terminated else None
        if t and (finished is None or t > finished):
            finished = t
    return PodInfo(pod.metadata.name, pod.status.phase, finished, labels.get(KEEP_LABEL) == "true")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="podreaper")
    ap.add_argument("--version", action="version", version="podreaper " + __version__)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO, stream=sys.stderr, format="%(asctime)s %(levelname)s %(message)s")
    min_age = timedelta(seconds=float(os.environ.get("PODREAPER_MIN_AGE_SECONDS", "3600")))

    from kubernetes import client, config
    try:
        config.load_incluster_config()
    except config.ConfigException:
        config.load_kube_config()
    core = client.CoreV1Api()
    ns = namespace()
    pods = [pod_info(p) for p in core.list_namespaced_pod(ns).items]
    doomed = select(pods, datetime.now(timezone.utc), min_age)
    for name in doomed:
        if args.dry_run:
            log.info("would delete pod %s/%s", ns, name)
        else:
            core.delete_namespaced_pod(name, ns)
            log.info("deleted pod %s/%s", ns, name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
