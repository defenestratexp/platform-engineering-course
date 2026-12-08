# l17 challenge: the CI workflow for notebin

**Type:** build to a contract, offline. **Time:** about 2 hours. **Needs:** Go 1.25+,
Python 3 with PyYAML. Optional: [actionlint](https://github.com/rhysd/actionlint) (if it's
installed, `verify.sh` runs it too). No GitHub account, no registry, no cloud.

notebin has tests (l14) and a Dockerfile (l16). Give it a pipeline that refuses to publish
an image that hasn't passed those tests, and publishes what passes in a way you can trace
back to a commit.

## The task

Write one or more GitHub Actions workflows in `work/.github/workflows/`. Arrange jobs and
steps however you like; the grader checks what the pipeline would *do*. It must:

**Run on the right events**

- On every `pull_request`, and on `push` to `main`. Never on `pull_request_target`.

**Test**

- A job runs `go vet ./...` and `go test` with `-race` and **without** `-short`, so the
  integration tests in `internal/models` run.
- That job sets `NOTEBIN_TEST_DSN` for the tests, pointing at a **MySQL service container**
  (`services:`) whose image is pinned to a version (`mysql:<version>`, not `mysql` or
  `:latest`). The integration tests need `multiStatements=true` in the DSN, and a database
  they're allowed to create and drop tables in.
- Go is installed with `actions/setup-go`, pinned with `go-version-file: go.mod` or an exact
  version.
- The test job has no write permissions.

**Build and push**

- The image is built (with `docker/build-push-action` or `docker build`) on **every** run,
  pull requests included.
- The job that builds and pushes **needs** the test job, so a failing test stops it.
- The image is **pushed only on push to main**: gate the push on
  `github.event_name == 'push'` (or the ref being `refs/heads/main`). A pull request never
  pushes.
- It's tagged with the commit, `github.sha`. Never `latest`.
- The pushed image's **digest is recorded**: refer to the build step's
  `steps.<id>.outputs.digest` (a job output, the job summary, or both).
- Registry login uses a secret or `github.token`, never a literal password. `ghcr.io` with
  `github.token` is the simplest choice.

**Least privilege and pinning**

- Top-level `permissions:` exists and grants no write access. `packages: write` appears only
  on the job that pushes.
- Every third-party action (anything outside `actions/` and `github/`) is pinned to a full
  40-character commit SHA. No action follows a branch.
- No literal access tokens anywhere.

Then the code itself must pass what the test job would run: `verify.sh` also runs
`go vet ./...` and `go test -short ./...` in `work/` (no database here; the grader's own
review checks that CI runs the full suite).

How the pushed image is promoted through staging and production by digest is
[10 l01](../../../10-cicd-gitops/l01-pipeline-design/)'s subject; this challenge stops at a
recorded digest.

## Setup

```bash
./setup.sh        # copies the starter (the app as l16 left it, with its Dockerfile) to work/
mkdir -p work/.github/workflows
```

There is no database for this lesson: CI brings its own. To find a commit SHA for an action
tag without opening a browser: `git ls-remote https://github.com/<owner>/<repo> <tag>`
(for an annotated tag, use the line ending in `^{}`).

## Done when

```bash
./verify.sh
```

It runs `check_workflow.py` over `work/.github`, which prints one line per problem, each
phrased as a consequence ("pull requests push images too"), not as a fix. Any layout with
the properties above passes. `check_workflow.py` names exactly what it checks; write your
workflow from this README first, and read the script afterwards if you want to compare.

And you can say, for each property above, what would go wrong without it.

## Rules

- **No AI assistance.** The GitHub Actions documentation and the action READMEs are your
  references.
- Don't edit `verify.sh`, `check_workflow.py`, the starter, or anything outside `work/`.
- Keep `MY-NOTES.md`.

There's nothing to tear down: this lesson starts no containers.
