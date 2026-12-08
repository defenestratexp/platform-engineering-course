#!/usr/bin/env python3
"""Static review of the shop-api pipeline in <work>/.github for l01.

Prints one line per problem and exits 1 if there are any, 0 if none. It checks
properties of the result, not a particular edit: any layout of workflows and jobs
that keeps the pipeline's purpose and closes the holes passes.
"""
import glob
import os
import re
import sys

import yaml

root = sys.argv[1]
problems = []


def bad(msg):
    if msg not in problems:
        problems.append(msg)


SHA = re.compile(r"^[0-9a-f]{40}$")
LOCAL_BUILD = "./.github/actions/build-image"


def load(path):
    try:
        with open(path) as f:
            return yaml.safe_load(f)
    except (OSError, yaml.YAMLError) as e:
        print(f"{os.path.relpath(path, root)} is not valid YAML: {e}")
        sys.exit(1)


def triggers(wf):
    on = wf.get("on", wf.get(True))  # PyYAML reads a bare `on:` key as True
    if isinstance(on, str):
        on = {on: None}
    elif isinstance(on, list):
        on = {k: None for k in on}
    return on or {}


def text(obj):
    return yaml.safe_dump(obj, default_flow_style=True, width=10**6) if obj is not None else ""


def is_third_party(uses):
    if uses.startswith("./") or uses.startswith("docker://"):
        return False
    return uses.split("/")[0] not in ("actions", "github")


def check_pinned(uses, where):
    if not is_third_party(uses):
        return
    ref = uses.split("@", 1)[1] if "@" in uses else ""
    if not SHA.match(ref):
        bad(f"{where}: third-party action '{uses}' is referenced by a tag or branch its owner can move; pin it to a full commit SHA.")
    elif len(set(ref)) == 1:
        bad(f"{where}: '{uses}' is not a real commit SHA.")


def pushes(step):
    w = step.get("with") or {}
    v = w.get("push", "false")
    return str(v).strip().lower() not in ("false", "")


def builds(step):
    u = str(step.get("uses", ""))
    return u == LOCAL_BUILD or u.startswith("docker/build-push-action@")


# ------------------------------------------------------------ the composite
action_path = os.path.join(root, ".github/actions/build-image/action.yml")
action = load(action_path) if os.path.exists(action_path) else None
action_digest_outputs = set()
if action:
    steps = ((action.get("runs") or {}).get("steps")) or []
    bp_ids = set()
    for s in steps:
        if isinstance(s, dict) and "uses" in s:
            check_pinned(str(s["uses"]), "build-image action")
            if str(s["uses"]).startswith("docker/build-push-action@") and s.get("id"):
                bp_ids.add(s["id"])
    for name, o in (action.get("outputs") or {}).items():
        val = str((o or {}).get("value", ""))
        if any(re.search(r"steps\.%s\.outputs\.digest\b" % re.escape(i), val) for i in bp_ids):
            action_digest_outputs.add(name)

# ------------------------------------------------------------ the workflows
files = sorted(glob.glob(os.path.join(root, ".github/workflows/*.y*ml")))
if not files:
    print("there are no workflow files in .github/workflows any more.")
    sys.exit(1)

pr_tests = False
release = None  # (name, wf) of the workflow that deploys on push to main

for path in files:
    name = os.path.basename(path)
    wf = load(path)
    if not isinstance(wf, dict):
        continue
    on = triggers(wf)
    events = set(on)
    jobs = wf.get("jobs") or {}

    # permissions: declared at the top, read-only there
    top = wf.get("permissions")
    if top is None:
        bad(f"{name}: no top-level permissions, so every job gets the repository's default token scope.")
    elif top == "write-all" or (isinstance(top, dict) and any(v == "write" for v in top.values())):
        bad(f"{name}: the workflow-level token can write; grant writes only on the jobs that need them.")

    untrusted_trigger = events & {"pull_request_target", "workflow_run"}
    if untrusted_trigger and re.search(r"secrets\.(?!GITHUB_TOKEN\b)", text(wf)):
        bad(f"{name}: secrets are available to a {sorted(untrusted_trigger)[0]} run, which executes for pull requests from forks.")

    for jname, job in jobs.items():
        job = job or {}
        steps = [s for s in (job.get("steps") or []) if isinstance(s, dict)]
        where = f"{name} job '{jname}'"
        for s in steps:
            if "uses" in s:
                check_pinned(str(s["uses"]), where)

        # pull_request_target running the PR's code
        if "pull_request_target" in events:
            for s in steps:
                ref = str((s.get("with") or {}).get("ref", ""))
                if str(s.get("uses", "")).startswith("actions/checkout") and re.search(r"pull_request\.head|head_ref|refs/pull", ref):
                    bad(f"{where} checks out the pull request's own code under pull_request_target, which runs with the base repository's secrets and token.")

        # job-level permissions
        jp = job.get("permissions")
        job_pushes = any(builds(s) and pushes(s) for s in steps)
        job_oidc = any(str(s.get("uses", "")).startswith("google-github-actions/auth@") for s in steps)
        if jp == "write-all":
            bad(f"{where} grants write-all.")
        elif isinstance(jp, dict):
            for scope, level in jp.items():
                if level != "write":
                    continue
                if scope == "packages" and job_pushes:
                    continue
                if scope == "id-token" and job_oidc:
                    continue
                bad(f"{where} grants {scope}: write, which it doesn't use.")
            uses_checkout = any(str(s.get("uses", "")).startswith("actions/checkout") for s in steps)
            if uses_checkout and jp.get("contents") not in ("read", "write"):
                bad(f"{where} sets its own permissions without contents: read, so actions/checkout can't read the repository.")
        effective = jp if jp is not None else top
        if job_oidc and not (isinstance(effective, dict) and effective.get("id-token") == "write"):
            bad(f"{where} can't get an OIDC token: it needs id-token: write.")

        # long-lived cloud keys
        jt = text(job)
        if re.search(r"credentials_json|GCP_SA_KEY|AWS_SECRET_ACCESS_KEY|AWS_ACCESS_KEY_ID", jt):
            bad(f"{where} still authenticates to the cloud with a long-lived key from repository secrets.")
        for s in steps:
            if str(s.get("uses", "")).startswith("google-github-actions/auth@") and not (s.get("with") or {}).get("workload_identity_provider"):
                bad(f"{where} calls google-github-actions/auth without workload identity federation.")

        runs = " ".join(str(s.get("run", "")) for s in steps)
        pr_events = events & {"pull_request", "pull_request_target"}
        if "make test" in runs and pr_events:
            pr_tests = True
            for ev in pr_events:
                cfg = on.get(ev) or {}
                if isinstance(cfg, dict) and ("paths" in cfg or "paths-ignore" in cfg):
                    bad(f"{name}: the required check runs behind a {ev} path filter, so pull requests outside those paths wait forever for a status that never comes.")
        if pr_events and job_pushes:
            bad(f"{where} pushes an image from a pull request.")

    push = on.get("push") if isinstance(on.get("push"), dict) else ({} if "push" in on else None)
    if push is not None and (not push.get("branches") or "main" in push.get("branches")):
        if any("deploy.sh" in text(j) for j in jobs.values()):
            release = (name, wf)

# ------------------------------------------------------------ the release
if not pr_tests:
    bad("nothing runs 'make test' on pull requests any more. The checks have to keep running.")
if release is None:
    bad("nothing deploys on a push to main any more. Releases have to keep working.")
else:
    name, wf = release
    jobs = wf.get("jobs") or {}

    def needs(j):
        n = (jobs.get(j) or {}).get("needs") or []
        return [n] if isinstance(n, str) else list(n)

    def ancestors(j, seen=None):
        seen = set() if seen is None else seen
        for n in needs(j):
            if n not in seen:
                seen.add(n)
                ancestors(n, seen)
        return seen

    build_jobs = {j: [s for s in ((jobs[j] or {}).get("steps") or []) if isinstance(s, dict) and builds(s)] for j in jobs}
    build_jobs = {j: s for j, s in build_jobs.items() if s}
    if len(build_jobs) != 1:
        bad(f"{name}: the image is built in {len(build_jobs)} jobs. Build once, then promote that exact image; a rebuild for production is not the image staging tested.")
    deploy = {}
    for j, job in jobs.items():
        for env in ("staging", "production"):
            for s in (job or {}).get("steps") or []:
                if isinstance(s, dict) and re.search(r"deploy\.sh\s+\"?%s\b" % env, str(s.get("run", ""))):
                    deploy[env] = (j, s)
    for env in ("staging", "production"):
        if env not in deploy:
            bad(f"{name}: nothing deploys to {env} any more.")
    if len(build_jobs) == 1 and len(deploy) == 2:
        b = next(iter(build_jobs))
        step = build_jobs[b][0]
        if not pushes(step):
            bad(f"{name}: the build job no longer pushes the image.")
        sid = step.get("id")
        digest_outputs = set()
        for oname, val in ((jobs[b] or {}).get("outputs") or {}).items():
            m = re.search(r"steps\.([\w-]+)\.outputs\.([\w-]+)", str(val))
            if not m or m.group(1) != sid:
                continue
            if step.get("uses") == LOCAL_BUILD and m.group(2) in action_digest_outputs:
                digest_outputs.add(oname)
            elif str(step.get("uses", "")).startswith("docker/build-push-action@") and m.group(2) == "digest":
                digest_outputs.add(oname)
        if not digest_outputs:
            bad(f"{name}: the build job doesn't expose the pushed image's digest as a job output, so later jobs can't deploy exactly that image.")
        for env, (j, s) in deploy.items():
            body = text(s) + text((jobs[j] or {}).get("env"))
            refs = [o for o in digest_outputs if re.search(r"needs\.%s\.outputs\.%s\b" % (re.escape(b), re.escape(o)), body)]
            if b not in needs(j) or not refs or "@" not in body:
                bad(f"{name}: the {env} deploy doesn't deploy the built image by digest (image@sha256:...) from the build job's outputs; a tag can point at something else by the time it runs.")
        if deploy["staging"][0] not in ancestors(deploy["production"][0]):
            bad(f"{name}: production can deploy without staging having deployed first.")
        prod_job = jobs[deploy["production"][0]] or {}
        envname = prod_job.get("environment")
        envname = envname.get("name") if isinstance(envname, dict) else envname
        if envname != "production":
            bad(f"{name}: the production deploy no longer runs in the 'production' environment, so its protection rules (reviewers, branch policy) don't apply.")

    # one deploy at a time, and never cancel one halfway
    wc = wf.get("concurrency")
    for env, (j, _) in deploy.items():
        jc = (jobs[j] or {}).get("concurrency")
        c = jc if jc is not None else wc
        if c is None:
            bad(f"{name}: nothing stops two {env} deploys running at once when two merges land close together.")
            continue
        if isinstance(c, dict) and str(c.get("cancel-in-progress", "false")).lower() == "true":
            bad(f"{name}: a new push would cancel a {env} deploy in progress, leaving it half-rolled-out.")

for p in problems:
    print(p)
sys.exit(1 if problems else 0)
