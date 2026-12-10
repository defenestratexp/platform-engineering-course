#!/usr/bin/env python3
"""Structure and platform-rule checker for the l05 challenge.

    pipecheck.py [-v] [WORK_DIR]     (default: the challenge's work/; -v lists what cleanup deletes)

Reads WORK_DIR/cloudbuild.yaml, clouddeploy.yaml, skaffold.yaml and cleanup-policy.json, and
platform.json and data/images.json from the challenge. Prints every problem found and exits 1
if there are any.

What this checks: the documents' structure as Cloud Build, Cloud Deploy, Skaffold and Artifact
Registry would read it (field names, references between steps, targets and profiles,
substitution rules), and the platform team's rules in the README. It simulates the cleanup
policy over the image list and the build's step ordering. It does NOT run anything: no build,
no deploy, no API calls. A config that passes here can still fail for reasons it can't see
(IAM, quotas, a missing API).
"""
import datetime as dt
import json
import os
import re
import sys

try:
    import yaml
except ImportError:
    print("NOT RUNNABLE: PyYAML is required (pip install pyyaml, or your distro's python3-yaml).", file=sys.stderr)
    sys.exit(2)

HERE = os.path.dirname(os.path.abspath(__file__))
CH = os.path.dirname(HERE)
BUILTINS = {"PROJECT_ID", "PROJECT_NUMBER", "BUILD_ID", "LOCATION", "TRIGGER_NAME", "COMMIT_SHA",
            "REVISION_ID", "SHORT_SHA", "REPO_NAME", "REPO_FULL_NAME", "BRANCH_NAME", "TAG_NAME",
            "REF_NAME", "TRIGGER_BUILD_CONFIG_PATH", "SERVICE_ACCOUNT_EMAIL", "SERVICE_ACCOUNT"}
BUILD_TOP = {"steps", "timeout", "queueTtl", "logsBucket", "options", "substitutions", "tags",
             "serviceAccount", "secrets", "availableSecrets", "artifacts", "images"}
STEP_KEYS = {"name", "args", "env", "dir", "id", "waitFor", "entrypoint", "secretEnv", "volumes",
             "timeout", "script", "allowFailure", "allowExitCodes", "automapSubstitutions"}
SAMPLE = {"COMMIT_SHA": "4f2a9c0d1e7b3a5c6d8e9f0a1b2c3d4e5f6a7b8c", "SHORT_SHA": "4f2a9c0",
          "BUILD_ID": "0e5c2d4a-91b7-4f3e-8a6d-2c1b0f9e8d7c", "PROJECT_ID": "exm-ci", "LOCATION": "us-central1"}
NAME_RE = re.compile(r"^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$")


class Checker:
    def __init__(self, work):
        self.work = work
        self.p = json.load(open(os.path.join(CH, "platform.json")))
        self.problems = []

    def bad(self, area, msg):
        self.problems.append(f"{area}: {msg}")

    def load_yaml(self, name, multi=False):
        path = os.path.join(self.work, name)
        if not os.path.exists(path):
            self.bad(name, "missing")
            return None
        try:
            with open(path) as f:
                return [d for d in yaml.safe_load_all(f) if d is not None] if multi else yaml.safe_load(f)
        except yaml.YAMLError as e:
            self.bad(name, f"not valid YAML: {e}")
            return None

    # ------------------------------------------------------------ Cloud Build ----

    def build(self):
        A = "cloudbuild.yaml"
        b = self.load_yaml(A)
        if not isinstance(b, dict):
            return None
        for k in b:
            if k not in BUILD_TOP:
                self.bad(A, f"unknown top-level field '{k}' (Cloud Build rejects the config)")
        subs = b.get("substitutions") or {}
        for k in subs:
            if not re.fullmatch(r"_[A-Z0-9_]+", str(k)):
                self.bad(A, f"user-defined substitution '{k}' must start with an underscore and use only uppercase letters, digits and underscores")
        steps = b.get("steps") or []
        if not steps:
            self.bad(A, "no steps")
            return None
        ids = [s.get("id") for s in steps if isinstance(s, dict)]
        if len([i for i in ids if i]) != len(set(i for i in ids if i)):
            self.bad(A, "step ids must be unique")
        # dependencies: no waitFor = every earlier step; ['-'] = none
        deps = {}
        for i, s in enumerate(steps):
            if not isinstance(s, dict) or "name" not in s:
                self.bad(A, f"step {i} has no 'name' (the builder image)")
                continue
            for k in s:
                if k not in STEP_KEYS:
                    self.bad(A, f"step {s.get('id', i)}: unknown field '{k}'")
            wf = s.get("waitFor")
            if wf is None:
                deps[i] = set(range(i))
            elif wf == ["-"]:
                deps[i] = set()
            else:
                deps[i] = set()
                for w in wf:
                    if w not in ids:
                        self.bad(A, f"step {s.get('id', i)} waits for '{w}', which is not a step id")
                    elif ids.index(w) >= i:
                        self.bad(A, f"step {s.get('id', i)} waits for a later step '{w}'")
                    else:
                        deps[i].add(ids.index(w))

        def before(i):
            seen, todo = set(), list(deps.get(i, ()))
            while todo:
                j = todo.pop()
                if j not in seen:
                    seen.add(j)
                    todo += deps.get(j, ())
            return seen

        # substitution use
        defined = set(subs) | BUILTINS
        text_fields = []
        for i, s in enumerate(steps):
            if isinstance(s, dict):
                for k in ("name", "entrypoint", "dir", "script"):
                    if isinstance(s.get(k), str):
                        text_fields.append((s.get("id", i), s[k]))
                for k in ("args", "env"):
                    for x in s.get(k) or []:
                        text_fields.append((s.get("id", i), str(x)))
        for x in b.get("images") or []:
            text_fields.append(("images", str(x)))
        for where, t in text_fields:
            for m in re.finditer(r"\$(\{)?([A-Za-z_][A-Za-z0-9_]*)", t.replace("$$", "")):
                if m.group(2) not in defined:
                    self.bad(A, f"{where}: ${m.group(2)} is neither a built-in nor a declared substitution (the build would fail; use $$ for a shell variable)")

        # secrets
        declared = {}
        for sm in ((b.get("availableSecrets") or {}).get("secretManager") or []):
            declared[sm.get("env")] = sm.get("versionName")
        for env, vn in declared.items():
            if vn != self.p["npm_token_secret"]:
                self.bad(A, f"secret '{env}' comes from {vn}; the platform's token is {self.p['npm_token_secret']}")
        for i, s in enumerate(steps):
            if not isinstance(s, dict):
                continue
            for e in s.get("env") or []:
                k, _, v = str(e).partition("=")
                if re.search(r"TOKEN|SECRET|PASSWORD|KEY", k, re.I) and v and "$" not in v:
                    self.bad(A, f"step {s.get('id', i)}: {k} is a plaintext secret in the config (it ends up in the repo and the build log); use availableSecrets + secretEnv")
            for se in s.get("secretEnv") or []:
                if se not in declared:
                    self.bad(A, f"step {s.get('id', i)}: secretEnv {se} is not declared under availableSecrets.secretManager")
            joined = " ".join(str(a) for a in s.get("args") or [])
            for m in re.finditer(r"\$\$([A-Z_][A-Z0-9_]*)", joined):
                if m.group(1) in declared and m.group(1) not in (s.get("secretEnv") or []):
                    self.bad(A, f"step {s.get('id', i)} uses $${m.group(1)} but doesn't list it in secretEnv")

        # identity, logging, pool
        if b.get("serviceAccount") != self.p["build_service_account"]:
            self.bad(A, f"builds must run as the dedicated service account {self.p['build_service_account']}")
        opts = b.get("options") or {}
        if b.get("serviceAccount") and not b.get("logsBucket") and (opts.get("logging") not in ("CLOUD_LOGGING_ONLY", "NONE")):
            self.bad(A, "a build with a user-specified service account must set options.logging (CLOUD_LOGGING_ONLY) or a logsBucket; Cloud Build rejects it otherwise")
        if ((opts.get("pool") or {}).get("name")) != self.p["private_pool"]:
            self.bad(A, f"builds must run in the private pool {self.p['private_pool']} (options.pool.name)")

        # the image
        repo = f"{self.p['artifact_registry_repo']}/{self.p['image_name']}"
        tests = [i for i, s in enumerate(steps) if isinstance(s, dict) and "npm test" in " ".join(str(a) for a in s.get("args") or [])]
        builds, pushes, release = [], [], None
        for i, s in enumerate(steps):
            if not isinstance(s, dict):
                continue
            a = [str(x) for x in s.get("args") or []]
            if "build" in a[:1] or (a and a[0] == "buildx" and "build" in a[:2]):
                for j, x in enumerate(a):
                    if x in ("-t", "--tag") and j + 1 < len(a):
                        builds.append((i, a[j + 1]))
                    elif x.startswith("--tag="):
                        builds.append((i, x.split("=", 1)[1]))
            if a[:1] == ["push"] and len(a) > 1:
                pushes.append((i, a[1]))
            if a[:3] == ["deploy", "releases", "create"]:
                release = (i, a)
        if not builds:
            self.bad(A, "no docker build step with a -t tag")
        tag = None
        for i, t in builds:
            if not t.startswith(repo + ":"):
                self.bad(A, f"the image {t} must go to Artifact Registry as {repo}:TAG")
                continue
            tg = t.split(":", 1)[1]
            if not re.fullmatch(r"\$\{?(COMMIT_SHA|SHORT_SHA)\}?", tg):
                self.bad(A, f"the image tag '{tg}' must identify the commit ($COMMIT_SHA or $SHORT_SHA); mutable tags like latest can't be traced or rolled back")
            if not tests or not (set(tests) & before(i)):
                self.bad(A, "the build step must run after the step that runs `npm test` (check waitFor)")
            tag = t
        if tag:
            if tag not in [str(x) for x in b.get("images") or []]:
                self.bad(A, f"list {tag} under images: so the build records its digest and provenance")
            pi = [i for i, t in pushes if t == tag]
            if not pi:
                self.bad(A, f"no step pushes {tag} (images: are pushed only after every step has finished, too late for the release step)")
            elif release and not (set(pi) & before(release[0])):
                self.bad(A, "the release step must run after the push step (check waitFor)")
        if not release:
            self.bad(A, "no step runs `gcloud deploy releases create`")
        else:
            i, a = release
            flags, pos = {}, []
            k = 3
            while k < len(a):
                x = a[k]
                if x.startswith("--"):
                    if "=" in x:
                        n, v = x[2:].split("=", 1)
                    else:
                        n, v = x[2:], a[k + 1] if k + 1 < len(a) else ""
                        k += 1
                    flags[n] = v
                else:
                    pos.append(x)
                k += 1

            def expand(v):
                for n, val in list(SAMPLE.items()) + [(k2, str(v2)) for k2, v2 in subs.items()]:
                    v = v.replace("${" + n + "}", val).replace("$" + n, val)
                return v
            name = expand(pos[0]) if pos else ""
            if not NAME_RE.match(name):
                self.bad(A, f"release name '{pos[0] if pos else ''}' expands to '{name}': Cloud Deploy names are lowercase letters, digits and hyphens, start with a letter, at most 63 characters")
            if flags.get("delivery-pipeline") != self.p["delivery_pipeline"]:
                self.bad(A, f"--delivery-pipeline must be {self.p['delivery_pipeline']}")
            if expand(flags.get("region", "")) != self.p["region"]:
                self.bad(A, f"--region must resolve to {self.p['region']}")
            imgs = dict(x.split("=", 1) for x in flags.get("images", "").split(",") if "=" in x)
            if tag and imgs.get(self.p["image_name"]) != tag:
                self.bad(A, f"--images must map {self.p['image_name']} to the image this build pushed ({tag})")
        return b

    # ----------------------------------------------------------- Cloud Deploy ----

    def deploy(self, profiles):
        A = "clouddeploy.yaml"
        docs = self.load_yaml(A, multi=True)
        if docs is None:
            return
        pipes = [d for d in docs if isinstance(d, dict) and d.get("kind") == "DeliveryPipeline"]
        targets = {(d.get("metadata") or {}).get("name"): d for d in docs if isinstance(d, dict) and d.get("kind") == "Target"}
        for d in docs:
            if not isinstance(d, dict) or d.get("apiVersion") != "deploy.cloud.google.com/v1":
                self.bad(A, "every document needs apiVersion: deploy.cloud.google.com/v1")
                break
        for n in targets:
            if not n or not NAME_RE.match(n):
                self.bad(A, f"target name '{n}' is not valid")
        if len(pipes) != 1:
            self.bad(A, "exactly one DeliveryPipeline is expected")
            return
        dp = pipes[0]
        if (dp.get("metadata") or {}).get("name") != self.p["delivery_pipeline"]:
            self.bad(A, f"the pipeline must be named {self.p['delivery_pipeline']}")
        stages = ((dp.get("serialPipeline") or {}).get("stages")) or []
        env_by_cluster = {e["cluster"]: e for e in self.p["environments"]}
        order = []
        for st in stages:
            tid = st.get("targetId")
            t = targets.get(tid)
            if t is None:
                self.bad(A, f"stage targetId '{tid}' has no Target document")
                continue
            for pr in st.get("profiles") or []:
                if pr not in profiles:
                    self.bad(A, f"stage {tid} uses Skaffold profile '{pr}', which skaffold.yaml doesn't define")
            cl = (t.get("gke") or {}).get("cluster", "")
            env = env_by_cluster.get(cl)
            if not env:
                if not re.fullmatch(r"projects/[^/]+/locations/[^/]+/clusters/[^/]+", cl or ""):
                    self.bad(A, f"target {tid}: gke.cluster must be projects/PROJECT/locations/LOCATION/clusters/NAME (got '{cl}')")
                else:
                    self.bad(A, f"target {tid}: {cl} is not one of the platform's clusters")
                continue
            order.append(env["name"])
            if bool(t.get("requireApproval", False)) != env["approval"]:
                self.bad(A, f"target {tid} ({env['name']}): requireApproval must be {str(env['approval']).lower()}")
            ecs = t.get("executionConfigs") or []
            ok = any({"RENDER", "DEPLOY"} <= set(ec.get("usages") or []) and ec.get("serviceAccount") == env["execution_sa"] for ec in ecs)
            if not ok:
                self.bad(A, f"target {tid} ({env['name']}): render and deploy must run as that environment's own execution service account, {env['execution_sa']}")
        want = [e["name"] for e in self.p["environments"]]
        if order != want and len(order) == len(stages):
            self.bad(A, f"the stages promote {' -> '.join(order)}; they must go {' -> '.join(want)}, each once")

    # ---------------------------------------------------------------- Skaffold ----

    def skaffold(self):
        A = "skaffold.yaml"
        s = self.load_yaml(A)
        if not isinstance(s, dict):
            return set()
        if not str(s.get("apiVersion", "")).startswith("skaffold/v4") or s.get("kind") != "Config":
            self.bad(A, "apiVersion must be a skaffold/v4 version and kind Config")
        raw = ((s.get("manifests") or {}).get("rawYaml")) or []
        if not raw:
            self.bad(A, "manifests.rawYaml lists no manifests")
        for m in raw:
            if not os.path.exists(os.path.join(self.work, m)):
                self.bad(A, f"manifest {m} doesn't exist (paths are relative to work/)")
        if "kubectl" not in (s.get("deploy") or {}):
            self.bad(A, "deploy.kubectl is required for GKE targets here")
        return {p.get("name") for p in s.get("profiles") or [] if isinstance(p, dict)}

    # -------------------------------------------------------- cleanup policy ----

    @staticmethod
    def duration(v):
        m = re.fullmatch(r"(\d+)([dhs])", str(v))
        if not m:
            raise ValueError(f"duration '{v}' must look like 30d, 12h or 86400s")
        unit = {"d": "days", "h": "hours", "s": "seconds"}[m.group(2)]
        return dt.timedelta(**{unit: int(m.group(1))})

    def cleanup(self):
        A = "cleanup-policy.json"
        path = os.path.join(self.work, A)
        try:
            pol = json.load(open(path))
        except FileNotFoundError:
            self.bad(A, "missing"); return None
        except json.JSONDecodeError as e:
            self.bad(A, f"not valid JSON: {e}"); return None
        if not isinstance(pol, list) or not pol:
            self.bad(A, "must be a non-empty list of policies"); return None
        rules = []
        for p in pol:
            n = p.get("name", "?")
            act = (p.get("action") or {}).get("type")
            if act not in ("Keep", "Delete"):
                self.bad(A, f"policy {n}: action.type must be Keep or Delete"); continue
            if ("condition" in p) == ("mostRecentVersions" in p):
                self.bad(A, f"policy {n}: give exactly one of condition or mostRecentVersions"); continue
            if "mostRecentVersions" in p and act != "Keep":
                self.bad(A, f"policy {n}: mostRecentVersions only works with Keep"); continue
            c = p.get("condition") or {}
            if c.get("tagState", "ANY") not in ("TAGGED", "UNTAGGED", "ANY"):
                self.bad(A, f"policy {n}: tagState must be TAGGED, UNTAGGED or ANY"); continue
            if c.get("tagPrefixes") and c.get("tagState") != "TAGGED":
                self.bad(A, f"policy {n}: tagPrefixes needs tagState TAGGED"); continue
            try:
                for k in ("olderThan", "newerThan"):
                    if k in c:
                        c[k + "_td"] = self.duration(c[k])
            except ValueError as e:
                self.bad(A, f"policy {n}: {e}"); continue
            rules.append((act, p))
        return rules

    def simulate(self, rules):
        data = json.load(open(os.path.join(CH, "data", "images.json")))
        now = dt.datetime.fromisoformat(data["now"].replace("Z", "+00:00"))
        deleted = set()
        for pkg, versions in data["packages"].items():
            newest = sorted(versions, key=lambda v: v["createTime"], reverse=True)
            for v in versions:
                age = now - dt.datetime.fromisoformat(v["createTime"].replace("Z", "+00:00"))

                def match(p):
                    if "mostRecentVersions" in p:
                        m = p["mostRecentVersions"]
                        if m.get("packageNamePrefixes") and not any(pkg.startswith(x) for x in m["packageNamePrefixes"]):
                            return False
                        return newest.index(v) < int(m.get("keepCount", 0))
                    c = p["condition"]
                    ts = c.get("tagState", "ANY")
                    if ts == "TAGGED" and not v["tags"] or ts == "UNTAGGED" and v["tags"]:
                        return False
                    if c.get("tagPrefixes") and not any(t.startswith(x) for t in v["tags"] for x in c["tagPrefixes"]):
                        return False
                    if c.get("packageNamePrefixes") and not any(pkg.startswith(x) for x in c["packageNamePrefixes"]):
                        return False
                    if c.get("versionNamePrefixes") and not any(v["version"].startswith(x) for x in c["versionNamePrefixes"]):
                        return False
                    if "olderThan_td" in c and not age > c["olderThan_td"]:
                        return False
                    if "newerThan_td" in c and not age < c["newerThan_td"]:
                        return False
                    return True
                if any(match(p) for a, p in rules if a == "Delete") and not any(match(p) for a, p in rules if a == "Keep"):
                    deleted.add(f"{pkg}@{v['version']}")
        return deleted


def main():
    args = [a for a in sys.argv[1:] if a != "-v"]
    work = args[0] if args else os.path.join(CH, "work")
    c = Checker(work)
    profiles = c.skaffold()
    c.build()
    c.deploy(profiles)
    rules = c.cleanup()
    if rules is not None and not any(p.startswith("cleanup-policy.json") for p in c.problems):
        deleted = c.simulate(rules)
        print(f"cleanup simulation: the policy would delete {len(deleted)} of the versions in data/images.json")
        if "-v" in sys.argv:
            for d in sorted(deleted):
                print("    delete " + d)
    for p in c.problems:
        print("  - " + p)
    sys.exit(1 if c.problems else 0)


if __name__ == "__main__":
    main()
