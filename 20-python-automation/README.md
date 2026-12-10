# 20 Python for automation

Platform scripts that fail loudly and safely, CLIs people can trust, HTTP APIs with retries and
pagination, the Google Cloud and Kubernetes SDKs, testing with pytest (graded by mutation), and
shipping a tool as a locked package, a slim non-root image and a least-privilege CronJob.
*(Gift, Behrman, Deza & Gheorghiu; Okken)*

Go is this course's main language ([01](../01-go-core/) to [03](../03-go-devops-tooling/)),
but most platform teams also run a lot of Python: glue scripts, cloud automation, CI helpers,
and the SDKs that every cloud ships first. This module is the Python a platform engineer is
expected to write and review: not the language basics, but the habits that make a script safe
to run unattended and a tool safe to hand to other teams. Each lesson points at the Go
equivalent where there is one.

Every challenge creates its own virtual environment in `challenge/.venv/` from a pinned
`requirements*.txt` (`setup.sh` does it; nothing is installed system-wide, no `sudo`). l03 and
l04 run small fake APIs on `127.0.0.1`, started by `setup.sh` and stopped by `teardown.sh`. The
cluster challenges (l04, l06) run on the k3d `practice` cluster in their own `m20-*`
namespaces. Cloud Storage in l04 is graded against a local emulator; the optional ☁ extension
on a real project is ungraded. Nothing in this module needs a cloud account.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Python for platform scripts: layout, subprocess, logging, config](l01-platform-scripts/) | fix to a contract: a backup script with shell injection, a password on argv, no timeouts, partial files and exit 0 on failure | Python 3.12+ |
| l02 | [Building CLIs: argparse, click and Typer, output formats, dry runs, signals](l02-building-clis/) | finish to a contract: a feature-flag CLI with subcommands, JSON/table output, idempotent writes, broken pipes and SIGINT/SIGTERM | Python 3.12+ |
| l03 | [Working with data and APIs: JSON, YAML, HTTP clients, retries and pagination](l03-data-and-apis/) | fix to a contract: an inventory report that misses pages, never retries, hangs, leaks its token and loads YAML unsafely; graded against a local fake API | Python 3.12+, network for the pinned packages |
| l04 | [Cloud and Kubernetes SDKs: credentials, pagination, retries, patch and watch](l04-cloud-and-k8s-sdks/) | build: an owner-labeling tool for Cloud Storage buckets (local emulator) and Deployments, with preconditions, pagination and a watch | k3d `practice`, Python 3.12+, network for the pinned packages |
| l05 | [Testing with pytest: fixtures, parametrize, fakes at the boundary, coverage](l05-testing-with-pytest/) | write the tests: they must pass on the reference code and kill 20 hidden mutants; then fix the bugs they find | Python 3.12+, network for the pinned packages |
| l06 | [Shipping Python tools: packaging, locks, CI gates, images and CronJobs](l06-shipping-python-tools/) | fix and finish: package a tool with an entry point and one version, lock it, pass ruff and mypy `--strict`, build a slim non-root image, run it as a safe CronJob with a Role | k3d `practice`, Docker, Python 3.12+, network |

Order: l01 → l02 → l03 → l04 → l06; l05 can come any time after l02 (and makes l06's tests
easier).

## Tool versions

Tested with Python 3.12.3, Docker 29.10, k3d 5.9.0, kubectl 1.37 and k3s 1.35. Packages are
pinned in each challenge's `requirements*.txt`; the main ones: httpx 0.29.0, PyYAML 6.0.4,
google-cloud-storage 3.18.0, kubernetes 37.0.3, pytest 9.2.0, pytest-cov 7.1.0, ruff 0.17.6,
mypy 2.4.1 and setuptools 84.2.1. l06's image builds from `python:3.12-slim`. The tutorials'
click and Typer examples target click 8.x and Typer 0.x; they aren't used by any challenge.
