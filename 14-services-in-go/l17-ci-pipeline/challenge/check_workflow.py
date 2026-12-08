#!/usr/bin/env python3
"""Offline review of the notebin CI workflow(s) in <work>/.github/workflows for l17.

Prints one line per problem and exits 1 if there are any, 0 if none. It checks
properties of the pipeline, not a particular layout: any arrangement of workflows,
jobs and steps that has these properties passes.
"""
import glob
import os
import re
import sys

import yaml

work = sys.argv[1]
problems = []


def bad(msg):
    if msg not in problems:
        problems.append(msg)


def dump(obj):
    return yaml.safe_dump(obj, default_flow_style=True, width=10**6) if obj is not None else ""


SHA = re.compile(r"^[0-9a-f]{40}$")
ON_PUSH = re.compile(r"github\.event_name\s*==\s*'push'|github\.ref\s*==\s*'refs/heads/main'|"
                     r"github\.event_name\s*!=\s*'pull_request'")

files = sorted(glob.glob(os.path.join(work, ".github", "workflows", "*.y*ml")))
if not files:
    print("there is no workflow in work/.github/workflows/.")
    sys.exit(1)

jobs = {}          # name -> (workflow file, job dict)
triggers = {}
top_perms = {}
for f in files:
    try:
        wf = yaml.safe_load(open(f))
    except yaml.YAMLError as e:
        print(f"{os.path.relpath(f, work)} is not valid YAML: {e}")
        sys.exit(1)
    if not isinstance(wf, dict):
        bad(f"{os.path.relpath(f, work)} is not a workflow.")
        continue
    on = wf.get("on", wf.get(True))  # PyYAML reads a bare `on:` key as True
    if isinstance(on, str):
        on = {on: None}
    elif isinstance(on, list):
        on = {k: None for k in on}
    for k, v in (on or {}).items():
        triggers.setdefault(k, []).append(v)
    if "permissions" not in wf:
        bad(f"{os.path.basename(f)} has no top-level permissions block: every job gets the repository's default token rights.")
    else:
        top_perms[f] = wf["permissions"]
    for name, job in (wf.get("jobs") or {}).items():
        jobs[name] = (f, job or {})

# --- triggers --------------------------------------------------------------
if "pull_request_target" in triggers:
    bad("pull_request_target runs fork code with the base repository's secrets and a write token; use pull_request.")
if "pull_request" not in triggers:
    bad("nothing runs on pull_request: a broken change is only found after it merges.")
push = triggers.get("push")
if push is None:
    bad("nothing runs on push to main: merged code is never built or published.")
else:
    branches = [b for v in push if isinstance(v, dict) for b in (v.get("branches") or [])]
    if branches and "main" not in branches:
        bad(f"push only triggers on {branches}, not main.")

# --- permissions -----------------------------------------------------------
for f, p in top_perms.items():
    text = dump(p)
    if p in ("write-all",) or "write" in text:
        bad(f"{os.path.basename(f)} grants write access at the top level ({text.strip()}): every job, tests included, gets it.")


def steps(job):
    return job.get("steps") or []


def needs(job):
    n = job.get("needs") or []
    return [n] if isinstance(n, str) else list(n)


def upstream(name, seen=None):
    seen = seen or set()
    for n in needs(jobs[name][1]) if name in jobs else []:
        if n not in seen:
            seen.add(n)
            upstream(n, seen)
    return seen


def run_text(step):
    return str(step.get("run") or "")


# --- tests -----------------------------------------------------------------
test_jobs = []
for name, (f, job) in jobs.items():
    runs = [run_text(s) for s in steps(job)]
    if any(re.search(r"\bgo\s+test\b", r) for r in runs):
        test_jobs.append(name)
        if not any(re.search(r"\bgo\s+vet\b", r) for r in runs):
            bad(f"job '{name}' runs go test but never go vet.")
        if not any(re.search(r"\bgo\s+test\b[^\n]*-race", r) for r in runs):
            bad(f"job '{name}' runs go test without -race.")
        if any(re.search(r"\bgo\s+test\b[^\n]*-short", r) for r in runs):
            bad(f"job '{name}' runs go test with -short: the integration tests never run in CI.")
        envtext = dump(job.get("env")) + "".join(dump(s.get("env")) for s in steps(job))
        if "NOTEBIN_TEST_DSN" not in envtext:
            bad(f"job '{name}' doesn't set NOTEBIN_TEST_DSN, so the integration tests skip.")
        services = job.get("services") or {}
        imgs = [str((v or {}).get("image", "")) for v in services.values()] if isinstance(services, dict) else []
        my = [i for i in imgs if i.split("/")[-1].startswith("mysql")]
        if not my:
            bad(f"job '{name}' has no MySQL service container for the integration tests.")
        for i in my:
            if ":" not in i.split("/")[-1] or i.endswith(":latest"):
                bad(f"the MySQL service image '{i}' isn't pinned to a version.")
        setup_go = [s for s in steps(job) if str(s.get("uses", "")).startswith("actions/setup-go@")]
        if not setup_go:
            bad(f"job '{name}' doesn't use actions/setup-go: the Go version is whatever the runner has today.")
        for s in setup_go:
            w = s.get("with") or {}
            ver = str(w.get("go-version", ""))
            if "go-version-file" not in w and not re.match(r"^1\.\d+(\.\d+)?$", ver):
                bad(f"setup-go in job '{name}' doesn't pin a Go version (go-version-file: go.mod, or an exact version).")
if not test_jobs:
    bad("no job runs go test.")

# --- image -----------------------------------------------------------------
build_steps = []   # (job name, step)
for name, (f, job) in jobs.items():
    for s in steps(job):
        uses = str(s.get("uses", ""))
        if uses.startswith("docker/build-push-action@") or re.search(r"\bdocker\s+(buildx\s+)?build\b", run_text(s)):
            build_steps.append((name, s))
if not build_steps:
    bad("no step builds the image (docker/build-push-action, or docker build).")

pushes = False
for name, s in build_steps:
    job = jobs[name][1]
    gate = dump(job.get("if")) + dump(s.get("if"))
    if ON_PUSH.search(gate):
        bad(f"the image build in job '{name}' only runs on push: pull requests should build the image too, without pushing it.")
    if name not in test_jobs and not set(test_jobs) & upstream(name):
        bad(f"job '{name}' builds and pushes without needing the test job: an image can ship when tests fail.")
    if str(s.get("uses", "")).startswith("docker/build-push-action@"):
        w = s.get("with") or {}
        p = w.get("push")
        if p is True or str(p).strip().lower() == "true":
            bad("build-push-action has push: true, so pull requests push images too.")
        elif p is not None and ON_PUSH.search(str(p)):
            pushes = True
        tags = str(w.get("tags", ""))
        if "latest" in tags:
            bad("the image is tagged latest: a moving tag can't be rolled back to and doesn't say what's running.")
        if not re.search(r"github\.sha|GITHUB_SHA", tags):
            bad("the image tag isn't the commit SHA (github.sha), so an image can't be traced to its commit.")
for name, (f, job) in jobs.items():
    for s in steps(job):
        if re.search(r"\bdocker\s+push\b", run_text(s)):
            if ON_PUSH.search(dump(job.get("if")) + dump(s.get("if"))):
                pushes = True
            else:
                bad(f"'docker push' in job '{name}' also runs on pull requests.")
            if "latest" in run_text(s):
                bad("a :latest tag is pushed.")
if build_steps and not pushes:
    bad("nothing pushes the image on a push to main (gate the push on github.event_name == 'push').")

alltext = "".join(open(f).read() for f in files)
if build_steps and not re.search(r"steps\.[\w-]+\.outputs\.digest|imagetools inspect|RepoDigests|--metadata-file|@sha256", alltext):
    bad("the pushed image's digest is never recorded (steps.<id>.outputs.digest): later stages can't deploy exactly what was tested.")

# --- registry credentials and pinning --------------------------------------
for name, (f, job) in jobs.items():
    for s in steps(job):
        uses = str(s.get("uses", ""))
        if uses.startswith("docker/login-action@"):
            pw = str((s.get("with") or {}).get("password", ""))
            if not re.match(r"^\$\{\{\s*(secrets\.\w+|github\.token)\s*\}\}$", pw.strip()):
                bad("the registry password in docker/login-action isn't a secret or github.token.")
        if re.search(r"\bdocker\s+login\b", run_text(s)) and "--password-stdin" not in run_text(s):
            bad("docker login without --password-stdin puts the password on a command line.")
        if uses and not uses.startswith("./") and not uses.startswith("docker://"):
            ref = uses.split("@", 1)[1] if "@" in uses else ""
            owner = uses.split("/")[0]
            if owner not in ("actions", "github") and not SHA.match(ref):
                bad(f"third-party action {uses} isn't pinned to a full commit SHA: whoever controls that tag controls your pipeline.")
            elif not ref or ref in ("main", "master"):
                bad(f"action {uses} follows a branch.")
        perms = dump(job.get("permissions"))
        if "packages: write" in perms.replace("{", "").replace("}", "") or "packages:write" in perms.replace(" ", ""):
            if not any(ON_PUSH.search(str((st.get("with") or {}).get("push", ""))) or re.search(r"\bdocker\s+push\b", run_text(st))
                       for st in steps(job)):
                bad(f"job '{name}' has packages: write but never pushes.")
for name in test_jobs:
    if "write" in dump(jobs[name][1].get("permissions")):
        bad(f"the test job '{name}' has write permissions it doesn't need.")
if re.search(r"AKIA[0-9A-Z]{16}|ghp_[0-9A-Za-z]{20,}|github_pat_", alltext):
    bad("a workflow contains what looks like a literal access token.")

for p in problems:
    print(p)
sys.exit(1 if problems else 0)
