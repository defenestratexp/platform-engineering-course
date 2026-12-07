# Platform SDK: a golden-path template for new services

**Budget:** ~2h  ·  **Needs:** Go 1.26+, Python 3, make, curl
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f05](../../../00-fundamentals/f05-go-toolchain/)

## The ask

From the platform lead:

> Every new service starts as a copy of whichever repo the engineer last worked in, so we
> have six Jenkinsfile styles, `:latest` base images, and services nobody can find an owner
> for. Give teams a template that produces a service that builds, tests, deploys and shows
> up in the catalog on day one. Make the right way the easy way: nobody has to use it, but
> it should be faster than copying.

## What you build

A template repo, `~/src/service-template` by default (`export
TEMPLATE_DIR=...`), with an executable `new-service` at its root:

```
new-service --version                  prints the template's version, X.Y.Z
new-service <name> <owner> <dest-dir>  non-interactive; creates the service in dest-dir
```

- `name`: `^[a-z][a-z0-9-]{1,30}$`. Anything else: exit non-zero and create nothing.
- `dest-dir` that exists and isn't empty: exit non-zero and touch nothing.
- Use any engine you like (cookiecutter and copier accept answers on the command line; a
  shell script with `sed` is fine too). Know what Backstage's `fetch:template` /
  `publish:github` / `catalog:register` steps would add on top.

### What a generated service must have

| File | Requirement |
| --- | --- |
| `go.mod` | `module go.example.com/<name>`, a `go 1.NN` line |
| `Makefile` | `make test` passes on a fresh service; `make build` produces `bin/<name>` |
| the binary | listens on `$PORT`; `GET /healthz` → 2xx; `GET /version` → JSON `{"name":"<name>","version":"..."}` |
| `Dockerfile` | every `FROM` pinned to a tag (not `latest`) or a digest |
| `Jenkinsfile` | `@Library('jenkins-shared-lib@v1.1.0') _` or another pinned version (p5), and `notifyJenkinsBuild` |
| `catalog-info.yaml` | Backstage descriptor: `apiVersion: backstage.io/v1alpha1`, `kind: Component`, `metadata.name: <name>`, `spec.type: service`, `spec.lifecycle: experimental`, `spec.owner: <owner>` |
| `.devcontainer/devcontainer.json` | plain JSON (no comments), `image` pinned |
| `README.md` | how to build, test and run it |
| `.template-version` | the template version that generated it, same as `--version` |

No template placeholders (`{{`, `}}`) may survive into the output, and nothing from one
service's name may leak into another's.

## Grading

```bash
./verify.sh
```

On a scratch copy of your template: `--version`; four bad names and a non-empty target
refused; then it generates `ledger` (owner `team-payments`) and `search-api` (owner
`team-search`) and, for each, checks the files above, runs `make test` and `make build`,
starts the binary and calls `/healthz` and `/version`. Needs Go, make, curl and python3.

## Read first

- Backstage docs: Software Templates and "Writing Templates" (`scaffolder.backstage.io/v1beta3`,
  parameters, steps, output), and the descriptor format (`kind: Component`, owner, lifecycle).
- Spotify, "How We Use Golden Paths to Solve Fragmentation in Our Software Ecosystem" (2020).
- containers.dev, the devcontainer.json reference and Features.
- *Platform Engineering* (Fournier & Nowland), ch 5 Platform as a Product.

## Rules

- **No AI assistance.** Decide in MY-NOTES what the template owns forever and what the team
  owns from the first commit.

## Done when

`verify.sh` prints PASS **and** you can answer the follow-up every interviewer asks: "you
shipped template 1.0.0 to 40 services, now 1.1.0 changes the Jenkinsfile. How do those 40
get it?" (`.template-version` tells you who's behind; copier/cruft-style updates, or a
bot opening PRs, or moving the shared part into the library so the template stays thin.)
