# l06 Shipping Python tools: packaging, locks, CI gates, images and CronJobs

By the end you can turn a script into an installable package with a command-line entry point
and one source of truth for its version, pin every dependency in a lock file and prove the
lock is complete, gate changes with ruff, mypy and pytest, build a small non-root container
image for a Python tool, and run it in Kubernetes as a CronJob that can't pile up, hang, or
reach further than it needs to.

## Why it matters on a platform team

A script becomes a platform tool the day someone else depends on it. Then "works on my laptop"
stops being enough: it has to install the same way in CI, in an image and on a colleague's
machine; a dependency release on PyPI must not change what runs in production; a refactor must
not slip past without lint, types and tests; and the CronJob that runs it must not, on a bad
night, start 50 copies or delete pods in the wrong namespace. This lesson is that last mile.
[03 l10](../../03-go-devops-tooling/l10-distributing-tools/) is the Go version, where the
answer is "one static binary"; in Python, the answer is a package, a lock and an image.

## Concepts

### A package with a command

```toml
[project]
name = "nodecheck"
version = "1.4.0"
requires-python = ">=3.12"
dependencies = ["kubernetes>=37,<38"]

[project.scripts]
nodecheck = "nodecheck.cli:main"

[build-system]
requires = ["setuptools>=75"]
build-backend = "setuptools.build_meta"

[tool.setuptools.packages.find]
where = ["src"]
```

- **`[build-system]`** names the **build backend**: the library that turns your source tree
  into distributions. setuptools is the long-standing default; hatchling, flit-core, pdm-backend
  and uv's `uv_build` are common alternatives. `pip install .` and `python -m build` both read
  this table, create an isolated environment with those requirements, and ask the backend to
  build.
- **Two distribution formats**: an **sdist** (`.tar.gz`, source to be built) and a **wheel**
  (`.whl`, a zip that is installed by unpacking: no code runs at install time). Ship wheels.
- **`[project.scripts]`** declares an entry point: at install time pip writes a small
  executable `bin/nodecheck` into the environment that imports `nodecheck.cli` and calls
  `main()`, passing its return value to `sys.exit`. That's how a package gets a command, on any
  platform, without you writing a shebang.
- **The src layout** (`src/nodecheck/`) means the tests and the CLI run against the installed
  package, never against stray files in the current directory.

**One version, one place.** The version is written once, in `pyproject.toml`. Code that needs
it reads the installed package's metadata:

```python
# src/nodecheck/__init__.py
from importlib.metadata import PackageNotFoundError, version

try:
    __version__ = version("nodecheck")
except PackageNotFoundError:     # a source tree that isn't installed
    __version__ = "0.0.0+unknown"
```

A `__version__ = "1.3.9"` literal in the code is a second copy that drifts. Tools such as
`setuptools-scm` or `hatch-vcs` go one step further and take the version from the git tag
(`dynamic = ["version"]`), so tagging *is* releasing. Use semantic versioning (major for a
breaking change to flags or output, minor for a feature, patch for a fix) and keep a short,
human-written changelog: it's the first thing anyone reads when a new version misbehaves.

### Dependencies: ranges in the package, pins in the lock

Two different lists, for two different jobs:

- **`dependencies` in `pyproject.toml`** says what the code is compatible with:
  `kubernetes>=37,<38`. A library must use ranges, or it can't be installed next to anything
  else.
- **A lock file** says exactly what gets installed for *this* deployment: every package,
  direct and transitive, at one version, ideally with hashes. An application or tool you
  deploy should always install from a lock. Otherwise a new release of some transitive
  dependency changes what runs in production on the next image build, without a commit.

Ways to produce a lock:

| Tool | Lock it writes | Notes |
|---|---|---|
| `pip freeze` in a clean venv | `requirements.txt` with `==` pins | no extra tool; no hashes; freeze from a venv that has *only* the runtime dependencies |
| `pip-compile` (pip-tools) | `requirements.txt` from `pyproject.toml`, `--generate-hashes` | resolves without installing; shows why each package is there |
| `uv lock` / `uv export` | `uv.lock`; `uv export --format requirements-txt` for pip | fast, cross-platform resolution |
| `poetry lock`, `pdm lock` | their own lock formats | if the project already uses them |

Installing from a lock: `pip install --no-deps -r requirements.lock`. With `--no-deps`, pip
installs exactly the listed lines and never resolves anything itself, so a missing entry is
not silently filled in from PyPI; `pip check` afterwards reports anything missing or
incompatible. With hashes in the file, pip switches to `--require-hashes` mode and refuses a
package whose bytes differ from the ones you locked, which protects against a tampered mirror or
a replaced upload. Let Dependabot or Renovate open pull requests that bump the lock, so updates
are reviewed and tested like any other change.

A supply-chain trap to know by name: **dependency confusion**. With `--extra-index-url`
pointing at a private index, pip considers *both* indexes and takes the highest version, so
anyone who publishes your internal package name to PyPI with a bigger version number wins. Use
`--index-url` with a private index that proxies PyPI (Artifact Registry and CodeArtifact both
can), not `--extra-index-url`.

### Quality gates: ruff, mypy, pytest

```toml
[tool.ruff]
target-version = "py312"

[tool.ruff.lint]
select = ["E", "F", "W", "B", "UP", "I"]   # pycodestyle, pyflakes, bugbear, pyupgrade, isort

[tool.mypy]
strict = true

[[tool.mypy.overrides]]
module = ["some_untyped_lib.*"]
ignore_missing_imports = true
```

- **ruff** is a linter and formatter in one fast binary. `ruff check` finds bugs and smells
  (unused imports, `except:` with no type, mutable default arguments, `import os, sys` on one
  line); `ruff check --fix` fixes the mechanical ones; `ruff format` formats like Black.
  `ruff rule B006` explains a rule. Select rule families deliberately; `F` and `B` catch real
  bugs.
- **mypy** checks type hints. `--strict` turns on everything that matters for a tool other
  people depend on: every function annotated, no implicit `Any`, no calling untyped functions
  from typed code. Third-party code either ships types (a `py.typed` marker, as the Kubernetes
  client now does), has a stub package (`types-PyYAML`, `types-requests`), or neither, in
  which case you add an override for that module. When one call is genuinely untyped, silence
  exactly that error on that line: `config.load_kube_config()  # type: ignore[no-untyped-call]`.
  A bare `# type: ignore` hides any future error on that line too.
- **pytest** runs the tests ([l05](../l05-testing-with-pytest/)).

All three run in CI on every pull request, with **pinned** versions of the tools (a new ruff
release adds rules; your build shouldn't go red because of it):

```yaml
# .github/workflows/ci.yml (the same steps work in any CI system)
jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-python@v5
        with: {python-version: "3.12"}
      - run: python -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
      - run: .venv/bin/ruff check . && .venv/bin/ruff format --check .
      - run: .venv/bin/mypy src
      - run: .venv/bin/python -m pytest
```

`pre-commit` runs the same checks locally before each commit, so CI is rarely the first to
complain. `tox` or `nox` run the suite across several Python versions when you need that.

### A small, non-root image

```dockerfile
# syntax=docker/dockerfile:1
FROM python:3.12-slim@sha256:<digest> AS build
ENV PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1
RUN python -m venv /opt/venv
WORKDIR /src
COPY requirements.lock ./
RUN /opt/venv/bin/pip install --no-deps -r requirements.lock
COPY pyproject.toml ./
COPY src ./src
RUN /opt/venv/bin/pip install --no-deps . && /opt/venv/bin/pip check

FROM python:3.12-slim@sha256:<digest>
RUN useradd --system --uid 10001 --no-create-home appuser
COPY --from=build /opt/venv /opt/venv
ENV PATH=/opt/venv/bin:$PATH PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
USER 10001
ENTRYPOINT ["nodecheck"]
```

Each line earns its place:

- **Base image.** `python:3.12-slim` (Debian, glibc) is the usual choice: small, and every
  wheel on PyPI works. Alpine is smaller but uses musl, so many packages have no wheel for it
  and build from source (slowly, needing compilers). Distroless Python images are smaller
  still but have no shell, which makes debugging harder. **Pin the base by digest** so a
  rebuild next month uses the same bytes; let a bot bump the digest.
- **Multi-stage.** Anything needed only to build (compilers, headers, pip's cache) stays in
  the first stage. The runtime stage copies the finished venv. A venv at the same path in both
  stages copies cleanly.
- **Layer order.** Dependencies change less often than your code, so install the lock first and
  copy `src/` after it: a code change then reuses the cached dependency layer.
- **`.dockerignore`** keeps the build context small and keeps out what must never ship:
  `.git`, `.venv`, `.env` files, caches, tests. `COPY . .` copies everything that isn't
  ignored, including secrets lying in the working directory; copying only what you need
  (`COPY src ./src`) is safer still.
- **A numeric non-root `USER`.** Kubernetes' `runAsNonRoot: true` can only verify a numeric
  UID: with `USER appuser` the kubelet refuses to start the container (`container has
  runAsNonRoot and image has non-numeric user (appuser), cannot verify user is non-root`).
- **`PYTHONUNBUFFERED=1`** so logs appear immediately in `kubectl logs`;
  **`PYTHONDONTWRITEBYTECODE=1`** so Python doesn't try to write `.pyc` files (a read-only root
  filesystem would refuse them anyway).
- **Exec-form `ENTRYPOINT ["nodecheck"]`** makes your process PID 1, so `SIGTERM` from the
  kubelet reaches it directly (shell form wraps it in `/bin/sh -c`, which doesn't forward
  signals). Your tool then handles `SIGTERM` as in [l02](../l02-building-clis/).

Scan the image in CI (module 11) and push it to Artifact Registry or ECR with an immutable tag
(the version, or the git SHA), never only `:latest`.

### Running it as a CronJob, safely

```yaml
apiVersion: batch/v1
kind: CronJob
metadata: {name: nodecheck, namespace: platform-tools}
spec:
  schedule: "*/15 * * * *"
  timeZone: Etc/UTC
  concurrencyPolicy: Forbid
  startingDeadlineSeconds: 300
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 1
      activeDeadlineSeconds: 600
      ttlSecondsAfterFinished: 3600
      template:
        spec:
          serviceAccountName: nodecheck
          restartPolicy: Never
          securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
          containers:
            - name: nodecheck
              image: REGION-docker.pkg.dev/PROJECT/tools/nodecheck:1.4.0
              resources:
                requests: {cpu: 50m, memory: 64Mi}
                limits: {cpu: 500m, memory: 256Mi}
              securityContext:
                allowPrivilegeEscalation: false
                readOnlyRootFilesystem: true
                capabilities: {drop: ["ALL"]}
```

What each setting prevents:

| Setting | Without it |
|---|---|
| `concurrencyPolicy: Forbid` | a slow run overlaps the next one (the default is `Allow`); two cleanup jobs race each other |
| `startingDeadlineSeconds` | after the controller misses schedules (an outage, a suspended CronJob), it starts the missed run late; if it counts more than 100 missed schedules it stops scheduling the CronJob at all |
| `backoffLimit` | the default of 6 retries a broken run with growing delays for many minutes |
| `activeDeadlineSeconds` | a hung run lives forever, and with `Forbid` no later run starts either |
| history limits, `ttlSecondsAfterFinished` | finished Jobs and their pods accumulate |
| `timeZone` | the schedule follows the controller's local time zone |
| `restartPolicy: Never` | with `OnFailure` the kubelet restarts the container in the same pod, and `backoffLimit` counts differently |
| resources | the pod is `BestEffort`: first to be evicted, and free to starve its neighbours |
| securityContext | the container runs with root-like defaults it doesn't need |

**RBAC: a Role, not a ClusterRole**, with only the verbs and resources the tool uses. "Delete
finished pods in this namespace" is `list` and `delete` on `pods` in a Role and RoleBinding in
that namespace. Check it the way an attacker would: `kubectl auth can-i delete pods -n default
--as=system:serviceaccount:platform-tools:nodecheck` must say `no`. If the tool needs cloud
APIs too, give its ServiceAccount a cloud identity through Workload Identity (GKE) or IRSA/Pod
Identity (EKS), never a key in a Secret.

**Read-only root filesystem and Python**: Python runs fine, but anything that writes to disk
(a temp file, a cache, a library that writes to `$HOME`) fails with `OSError: [Errno 30]
Read-only file system`. Mount an `emptyDir` at `/tmp` (and set `HOME=/tmp` if a library insists)
rather than giving up the setting.

**Testing it** without waiting for the schedule: `kubectl create job --from=cronjob/nodecheck
nodecheck-manual-1`, then `kubectl logs -f job/nodecheck-manual-1`.

## Try it

Uses the challenge's `.venv/` (run the [challenge](challenge/)'s `./setup.sh` first): it has
pinned `setuptools`, `ruff` and `mypy`. Start from the `challenge/` directory.

```bash
VENV=$PWD/.venv
mkdir -p /tmp/m20-l06/src/hello && cd /tmp/m20-l06
cat > pyproject.toml <<'EOF'
[project]
name = "hello-tool"
version = "0.3.0"
requires-python = ">=3.12"

[project.scripts]
hello-tool = "hello.cli:main"

[build-system]
requires = ["setuptools>=75"]
build-backend = "setuptools.build_meta"

[tool.setuptools.packages.find]
where = ["src"]
EOF
cat > src/hello/__init__.py <<'EOF'
from importlib.metadata import version

__version__ = version("hello-tool")
EOF
cat > src/hello/cli.py <<'EOF'
import os, sys
from hello import __version__


def main(argv=None):
    print(f"hello-tool {__version__}")
    return 0
EOF
$VENV/bin/pip wheel -q --no-deps --no-build-isolation -w dist .
python3 -m zipfile -l dist/hello_tool-0.3.0-py3-none-any.whl
python3 -m venv /tmp/m20-l06/v && /tmp/m20-l06/v/bin/pip install -q dist/*.whl
/tmp/m20-l06/v/bin/hello-tool; cat /tmp/m20-l06/v/bin/hello-tool
$VENV/bin/ruff check --isolated --select E,F,I src; $VENV/bin/mypy --strict src
cd / && rm -rf /tmp/m20-l06
```

The wheel listing shows the package and a `.dist-info/entry_points.txt`; the installed
`hello-tool` prints `hello-tool 0.3.0` and is a small generated script that imports
`hello.cli` and calls `main`. Then ruff reports four problems, all fixable with `--fix`:
`E401` (multiple imports on one line), `I001` (the import block isn't sorted) and `F401` twice
(`os` and `sys` imported but unused); mypy `--strict` reports `Function is missing a type
annotation  [no-untyped-def]` for `main`.

## Common mistakes

- **No lock**: `pip install kubernetes` in a Dockerfile installs whatever is newest on the day
  of the build.
- **The version in two places** (`pyproject.toml` and a `__version__` literal): one of them is
  always wrong.
- **`--extra-index-url`** for a private index: dependency confusion.
- **`COPY . .` with no `.dockerignore`**: `.env`, `.git` and a 200 MB `.venv` in the image.
- **Running as root**, or as a *named* user that `runAsNonRoot` can't verify.
- **Shell-form `CMD python tool.py`**: `/bin/sh` is PID 1 and `SIGTERM` never reaches Python.
- **`concurrencyPolicy: Allow`** (the default) for a job that mutates things.
- **No `activeDeadlineSeconds`**: one hung run blocks every later one under `Forbid`.
- **A ClusterRole with `"*"` verbs** "to make it work": the tool can now delete any pod in
  the cluster, and so can anyone who can run code as its ServiceAccount.
- **`kubectl apply` after removing objects from a manifest** and expecting them to go away:
  apply only creates and updates. Delete removed objects yourself (or use pruning, GitOps).
- **Blanket `# type: ignore` and `# noqa`**: they hide the next real error on that line.

## AWS ↔ GCP

| | Google Cloud | AWS |
|---|---|---|
| Container registry | Artifact Registry (Docker repos) | ECR |
| Private Python packages | Artifact Registry (Python repos, can proxy PyPI) | CodeArtifact |
| Pod → cloud identity | GKE Workload Identity | IRSA or EKS Pod Identity |
| Scheduled container without Kubernetes | Cloud Scheduler + Cloud Run jobs | EventBridge Scheduler + ECS tasks or Lambda |
| Build service | Cloud Build | CodeBuild |

## Check yourself

1. What does pip create for a `[project.scripts]` entry, and why is that better than shipping
   `tool.py` with a shebang?
2. Why does a library use `kubernetes>=37,<38` while the tool's image installs
   `kubernetes==37.0.3` from a lock?
3. Your lock is installed with `pip install --no-deps -r requirements.lock`. Why `--no-deps`,
   and what catches a missing transitive dependency?
4. The kubelet refuses to start a container with `runAsNonRoot: true` although the Dockerfile
   says `USER app`. Why?
5. A cleanup CronJob runs every 10 minutes and one night a run hangs. Which two settings
   decide what happens next, and what do you want them set to?
6. Why must the reaper's permissions be a Role and RoleBinding, and how do you prove it can't
   delete pods in another namespace?

<details>
<summary>Answers</summary>

1. A small executable in the environment's `bin/` that imports the module and calls the
   function, with the right interpreter (the venv's) baked in. It works on any platform,
   needs no `chmod` or shebang, and the command name is decoupled from the file layout.
2. A library has to coexist with other packages in someone else's environment, so it states
   the range it's compatible with. A deployable tool wants every build to install exactly the
   same, tested versions, so it installs from a lock.
3. So pip installs exactly what's listed and never resolves (or silently adds) anything
   itself. `pip check` afterwards reports any requirement that isn't satisfied, which is how a
   missing transitive dependency shows up.
4. `runAsNonRoot` can only be enforced against a numeric UID; with a user *name* the kubelet
   can't tell whether it maps to UID 0, so it refuses. Use `USER 10001`.
5. `activeDeadlineSeconds` (kill the hung run after a bounded time) and `concurrencyPolicy`
   (`Forbid`, so no second copy starts alongside it). With `Forbid` and no deadline, the hung run
   blocks every later run forever.
6. A ClusterRole/ClusterRoleBinding (or a ClusterRole bound cluster-wide) grants the verbs in
   every namespace. A Role and RoleBinding grant them only in their own namespace. Prove it with
   `kubectl auth can-i delete pods -n default --as=system:serviceaccount:NS:NAME` → `no`.

</details>

## Further reading

- *Python for DevOps* (Gift, Behrman, Deza, Gheorghiu): ch. 5, "Package Management"
  (versioning, changelogs, native and system packages; the book uses `setup.py`, which
  `pyproject.toml` replaces), ch. 6, "Continuous Integration and Continuous Deployment", and
  ch. 11, "Container Technologies: Docker and Docker Compose".
- *Python Testing with pytest*, 2nd ed. (Okken): ch. 11, "tox and Continuous Integration", and
  Appendix 2, "pip".
- Python Packaging User Guide: [Writing your pyproject.toml](https://packaging.python.org/en/latest/guides/writing-pyproject-toml/),
  [entry points](https://packaging.python.org/en/latest/specifications/entry-points/),
  [single-sourcing the version](https://packaging.python.org/en/latest/discussions/single-source-version/).
- pip: [secure installs and hash-checking mode](https://pip.pypa.io/en/stable/topics/secure-installs/);
  [pip-tools](https://pip-tools.readthedocs.io/); [uv: locking](https://docs.astral.sh/uv/concepts/projects/sync/).
- [ruff](https://docs.astral.sh/ruff/) and [mypy: running mypy and managing imports](https://mypy.readthedocs.io/en/stable/running_mypy.html).
- Kubernetes docs: [CronJob](https://kubernetes.io/docs/concepts/workloads/controllers/cron-jobs/),
  [Jobs](https://kubernetes.io/docs/concepts/workloads/controllers/job/),
  [Using RBAC authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/),
  [Configure a security context](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/).
- Docker docs: [multi-stage builds](https://docs.docker.com/build/building/multi-stage/),
  [.dockerignore](https://docs.docker.com/build/concepts/context/#dockerignore-files).
