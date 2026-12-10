# l06 notes

## Packaging
How the version gets from pyproject.toml to `podreaper --version`:

What `[project.scripts]` generates in the venv's bin/:

## The lock
How I produced requirements.lock, and how I'd update one dependency next month:

Why `--no-deps` and `pip check` together prove the lock is complete:

## Lint and types
What ruff and mypy --strict found in the starter, and each `# type: ignore` I kept (and why):

## The image
| | Starter | Mine |
|---|---|---|
| Size | | |
| User | | |
| Base image | | |

Why the USER has to be numeric for runAsNonRoot:

What .dockerignore keeps out, and what a selective COPY keeps out:

## The CronJob
What each safety setting prevents (concurrencyPolicy, startingDeadlineSeconds, backoffLimit,
activeDeadlineSeconds, history limits):

How I found and removed the starter's cluster-wide RBAC after switching to a Role:

## What verify.sh caught that I missed
