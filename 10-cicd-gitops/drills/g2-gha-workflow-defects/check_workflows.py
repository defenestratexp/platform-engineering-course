#!/usr/bin/env python3
"""Static checks for g2-gha-workflow-defects. Exit 0 PASS, 1 FAIL (first finding printed).

Checks the OUTCOME, not a particular edit: any workflow layout that keeps the two jobs
working (tests on pull requests, deploys on push to main) and closes the five holes passes.
"""
import glob, os, re, sys
import yaml

root = sys.argv[1]
files = sorted(glob.glob(os.path.join(root, ".github/workflows/*.y*ml")))
findings = []
def bad(msg): findings.append(msg)

if not files:
    print("FAIL: there are no workflow files left in repo/.github/workflows."); sys.exit(1)

UNTRUSTED = re.compile(r"\$\{\{\s*github\.(head_ref|event\.(pull_request|issue|comment|review|review_comment|discussion|head_commit|commits|pages|workflow_run)\b)")
SHA = re.compile(r"^[0-9a-f]{40}$")
OK_WRITE = {"id-token"}

test_on_pr = deploy_on_push = deploy_uses_role = False

for path in files:
    name = os.path.basename(path)
    try:
        wf = yaml.safe_load(open(path))
    except yaml.YAMLError as e:
        print(f"FAIL: {name} is not valid YAML: {e}"); sys.exit(1)
    if not isinstance(wf, dict):
        continue
    on = wf.get("on", wf.get(True))          # PyYAML reads a bare `on:` key as True
    if isinstance(on, str): on = {on: None}
    if isinstance(on, list): on = {k: None for k in on}
    on = on or {}
    events = set(on)

    # 1. permissions: declared at the top, least privilege
    def check_perms(p, where):
        if p in ("write-all",):
            bad(f"{name}: {where} grants write-all.")
        elif isinstance(p, dict):
            for scope, level in p.items():
                if level == "write" and scope not in OK_WRITE:
                    bad(f"{name}: {where} grants {scope}: write, which nothing here needs.")
    if "permissions" not in wf:
        bad(f"{name}: no top-level permissions block, so every job gets the repository default token scope.")
    else:
        check_perms(wf["permissions"], "the workflow")

    for jname, job in (wf.get("jobs") or {}).items():
        job = job or {}
        if "permissions" in job: check_perms(job["permissions"], f"job '{jname}'")
        steps = job.get("steps") or []
        text = yaml.safe_dump(job)
        runs = " ".join(str(s.get("run", "")) for s in steps if isinstance(s, dict))

        # 2. untrusted input interpolated into a shell
        for s in steps:
            if isinstance(s, dict) and "run" in s and UNTRUSTED.search(str(s["run"])):
                bad(f"{name}: job '{jname}' expands attacker-controlled event text directly inside a run: script.")

        # 3. pull_request_target running the PR's own code
        if "pull_request_target" in events:
            for s in steps:
                if not isinstance(s, dict): continue
                ref = str((s.get("with") or {}).get("ref", ""))
                if str(s.get("uses", "")).startswith("actions/checkout") and ("pull_request.head" in ref or "head_ref" in ref):
                    bad(f"{name}: job '{jname}' checks out the pull request's code under pull_request_target, "
                        "which runs with the base repository's secrets and write token.")

        # 4. long-lived cloud keys
        if re.search(r"secrets\.AWS_(SECRET_)?ACCESS_KEY", text):
            bad(f"{name}: job '{jname}' still uses long-lived AWS access keys from repository secrets.")

        # 5. third-party actions pinned to a mutable tag
        for s in steps:
            if not isinstance(s, dict) or "uses" not in s: continue
            uses = str(s["uses"])
            if uses.startswith("./") or uses.startswith("docker://"): continue
            owner = uses.split("/")[0]
            ref = uses.split("@")[1] if "@" in uses else ""
            if owner not in ("actions", "github") and not SHA.match(ref):
                bad(f"{name}: third-party action '{uses}' is pinned to a tag or branch, which its owner can move.")

        # what the workflow is for has to keep working
        cond = str(job.get("if", ""))
        if "make test" in runs and ("pull_request" in events or "pull_request_target" in events):
            test_on_pr = True
        if "make deploy" in runs:
            pr_events = events & {"pull_request", "pull_request_target"}
            push = on.get("push") if isinstance(on, dict) else None
            branches = (push or {}).get("branches", []) if isinstance(push, dict) else []
            if "push" in events and (not branches or "main" in branches):
                if not pr_events or re.search(r"event_name\s*==\s*'push'|github\.ref\s*==\s*'refs/heads/main'", cond):
                    deploy_on_push = True
                else:
                    bad(f"{name}: job '{jname}' deploys, and nothing stops it running on a pull request event.")
            for s in steps:
                if isinstance(s, dict) and str(s.get("uses", "")).startswith("aws-actions/configure-aws-credentials") \
                        and (s.get("with") or {}).get("role-to-assume"):
                    deploy_uses_role = True

if findings:
    print("FAIL: " + findings[0])
    if len(findings) > 1:
        print(f"      ...and {len(findings) - 1} more finding(s).")
    sys.exit(1)
if not test_on_pr:
    print("FAIL: nothing runs 'make test' on pull requests any more. The tests have to keep running."); sys.exit(1)
if not deploy_on_push:
    print("FAIL: nothing runs 'make deploy' on a push to main any more. Deploys have to keep working."); sys.exit(1)
if not deploy_uses_role:
    print("FAIL: the deploy no longer gets AWS credentials at all. It still has to reach AWS."); sys.exit(1)
sys.exit(0)
