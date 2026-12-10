# l06 challenge: ship `podreaper`

**Type:** fix and finish to a contract. **Time:** 2-3 hours. **Needs:** Python 3.12+,
Docker, `k3d` and the k3d cluster `practice` (`kubectl` context `k3d-practice`), network access
(the first `setup.sh` installs the pinned tools from `requirements-dev.txt` into `.venv/`;
`docker build` pulls `python:3.12-slim` and your Dockerfile's `pip install` downloads
packages). Namespace `m20-l06`. Image `podreaper:dev`, imported into the k3d nodes.

## The ticket

> **PLAT-912** · Priority: medium
>
> `podreaper` cleans up finished pods in batch namespaces. It works on the laptop of the
> person who wrote it. To run it as a CronJob in every batch namespace it needs to become a
> real, shippable tool: installable with a `podreaper` command, a version that's the same
> everywhere, pinned dependencies, lint and type checks CI can enforce, a small image that
> doesn't run as root, and a CronJob that can't pile up, can't hang forever, and can't delete
> pods anywhere except its own namespace. Right now its RBAC lets it delete any pod in the
> cluster.

## Setup

```bash
./setup.sh        # .venv/ with the pinned tools, namespace m20-l06, work/ from starter/
cd work
../.venv/bin/ruff check . ; ../.venv/bin/python -m pytest
./teardown.sh     # from challenge/, when you're done
```

`work/` holds the tool as a single `podreaper.py`, one test, a `pyproject.toml` that doesn't
install a command, a `Dockerfile` and `deploy/podreaper.yaml`. The tool's **logic** is right:
it deletes `Succeeded` and `Failed` pods older than `PODREAPER_MIN_AGE_SECONDS` (default 3600)
in its own namespace, except pods labelled `podreaper.example.com/keep=true`. Keep that
behaviour. Everything around it is yours to fix.

## The contract

**Layout and quality.** The package lives in `work/src/podreaper/` (the src layout), tests in
`work/tests/`. From `work/`, all of these pass with the pinned tools in `.venv/`:

- `ruff check --isolated --target-version py312 --select E4,E7,E9,F,W,B,UP,I src tests`
- `ruff format --isolated --check src tests`
- `mypy --strict src` (your `pyproject.toml` may add per-module settings for third-party code;
  don't switch the strictness off)
- `pytest tests` (with `src` on the import path)

**Packaging.** `pyproject.toml` builds with setuptools. Installing the package creates a
`podreaper` command; `podreaper --version` prints `podreaper VERSION`, where `VERSION` is the
`version` in `pyproject.toml`'s `[project]` table. That's the **only** place the version is
written: change it there and `--version` follows.

**Locked dependencies.** `work/requirements.lock` lists every runtime dependency, direct and
transitive, as `name==version` (`--hash=sha256:...` options are allowed). In a fresh venv,
`pip install --no-deps -r requirements.lock` followed by `pip install --no-deps` of your wheel
must leave `pip check` happy.

**The image.** `docker build -t podreaper:dev work/` builds an image that:

- runs `podreaper` as its entrypoint (`docker run --rm podreaper:dev --version` works);
- runs as a **numeric** non-root user;
- has the dependency versions from `requirements.lock`;
- contains no compiler or build tools, none of your tests, and nothing from the build context
  that shouldn't ship (`verify.sh` puts a `.env` and a `.venv/` into the context to check);
- is under 600 MB.

**The deployment.** `kubectl apply -f work/deploy/` creates, in namespace `m20-l06`:

- a ServiceAccount `podreaper` that can `list` and `delete` pods in `m20-l06`, and nothing
  else: no other verbs, no other resources, no other namespaces;
- a CronJob `podreaper` that runs image `podreaper:dev` (pull policy `IfNotPresent` or `Never`:
  the image only exists on the nodes) as that ServiceAccount, with: `concurrencyPolicy:
  Forbid`; `startingDeadlineSeconds`; both history limits set to at most 5; a job
  `backoffLimit` of at most 2 and an `activeDeadlineSeconds`; exactly one container with
  `runAsNonRoot`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, all
  capabilities dropped, and CPU and memory requests and limits.

A Job created from the CronJob must succeed and do the tool's job.

## Done when

```bash
./verify.sh       # exit 0 = PASS (about a minute; longer the first time)
```

`verify.sh` runs the quality gates; builds a wheel and installs it with your lock in a fresh
venv; bumps the version in a copy of `pyproject.toml` and checks `--version` follows; builds the
image and inspects it; imports it into k3d with `k3d image import`; applies `work/deploy/`;
checks the CronJob and asks `kubectl auth can-i` what the ServiceAccount may do; then creates
four test pods (succeeded, failed, succeeded-but-kept, running), runs a Job from your CronJob
with `PODREAPER_MIN_AGE_SECONDS=0`, and checks which pods are left.

## Rules

- No AI assistance. `ruff rule <CODE>`, `mypy --help`, `pip help install`, `docker build
  --help`, `kubectl explain cronjob.spec`, the [l06 tutorial](../README.md) and the official
  docs are your references.
- Don't edit `verify.sh` or `starter/`, and don't weaken the checks through configuration
  (`ignore_errors`, blanket `# noqa`, `# type: ignore` without an error code).
- `kubectl apply` never deletes objects you remove from a manifest. If you applied the
  starter's RBAC, clean up what it created yourself, and write down how you found it.
- In `MY-NOTES.md`, record the image size before and after, and every `# type: ignore` you
  kept with the reason.
