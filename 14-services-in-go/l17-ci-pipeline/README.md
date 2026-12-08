# l17 A CI pipeline: test, build, push by commit

By the end you can write a GitHub Actions workflow for a Go service that runs vet and the
full test suite (integration tests included, against a throwaway database container) on
every pull request, builds the image on every change, pushes it only from the main branch,
tags it with the commit it came from, records its digest, and does all of that with the
least privilege and no third-party code that can change under you.

## Why it matters on a platform team

The pipeline decides what reaches production, and it holds the credentials to put it there.
A pipeline that publishes images before tests pass, tags everything `latest`, or hands a
write token to code from a stranger's pull request is a production incident waiting for a
date. Platform teams write the reusable workflows and templates that service repositories
copy, so they need to read a workflow file and see what it will do on each kind of event,
with which permissions, before anyone merges it.

[10 l01 Pipeline design](../../10-cicd-gitops/l01-pipeline-design/) covers the full release
pipeline (staging, production, environments with reviewers, promotion by digest, workload
identity). This lesson is the first half of it, for one service: the CI that produces the
artifact.

## Concepts

### Anatomy of a workflow

A workflow is a YAML file in `.github/workflows/`. It names the **events** that trigger it
(`on:`), and contains **jobs**. Each job runs on a fresh virtual machine (`runs-on:`) and is a
list of **steps**: either a shell command (`run:`) or an **action** (`uses:`), which is
reusable code from another repository.

```yaml
name: checks
on:
  pull_request:
  push:
    branches: [main]
jobs:
  lint:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@<sha>   # put the repository on the runner
      - run: make lint
  package:
    needs: lint                       # starts only if lint succeeded
    runs-on: ubuntu-24.04
    steps:
      - run: echo "event=${{ github.event_name }} ref=${{ github.ref }} sha=${{ github.sha }}"
```

Jobs run in parallel unless `needs:` orders them, and a job whose `needs` failed is skipped.
`if:` on a job or step decides whether it runs, using **expressions** (`${{ ... }}`) over
contexts like `github.event_name`, `github.ref` and `github.sha`.

### Which events, and what they're trusted with

- **`pull_request`** runs the workflow from the pull request's merge commit. For a pull
  request from a fork, GitHub gives the run **no secrets** and a **read-only** token. That is
  what makes it safe to run a stranger's code.
- **`push`** to `main` runs after a merge, with the repository's secrets and whatever
  permissions the workflow asks for. This is where publishing belongs.
- **`pull_request_target`** runs in the context of the *base* branch, with secrets and a
  write-capable token, and it exists for workflows that label or comment on pull requests.
  If such a workflow checks out and builds the pull request's code, the stranger's code runs
  with your secrets. Don't use it for CI.

### The token and `permissions:`

Every job gets a short-lived `GITHUB_TOKEN` (also available as `github.token`) scoped to the
repository. What it may do is set by `permissions:`, at the top of the workflow (a default
for all jobs) or on a job (which replaces the default for that job). Without a
`permissions:` block, the token gets the repository's or organisation's default, which may
be read-write on everything.

```yaml
permissions:
  contents: read          # the default for every job: clone the repository, nothing else

jobs:
  publish:
    permissions:
      contents: read
      packages: write     # only this job may push to GitHub Packages (ghcr.io)
```

Ask for write access only on the job that needs it. A test job runs your whole dependency
tree's code; it should not hold a token that can push images.

### Service containers: a real database for integration tests

A job can start containers alongside the runner with `services:`. They're on the same
network, started before the steps run, and removed after the job. With `ports:` they're
reachable from the runner on `localhost`:

```yaml
jobs:
  test:
    runs-on: ubuntu-24.04
    services:
      cache:
        image: redis:7.4.1
        ports: ["6379:6379"]
        options: >-
          --health-cmd "redis-cli ping"
          --health-interval 5s --health-retries 10
    steps:
      - uses: actions/checkout@<sha>
      - run: go test ./...
        env:
          CACHE_ADDR: localhost:6379
```

The `options` health check matters: without it the steps may start while the database is
still initialising, and the first test fails with `connection refused`. Pin the service image
to a version for the same reason you pin everything else. A password for a database that
lives only as long as the job protects nothing, so it can be a literal in the file; fork pull
requests get no secrets anyway, and a service whose password comes from a secret would fail
to start for them.

### Pinning the toolchain

`actions/setup-go` installs Go. Give it `go-version-file: go.mod` (it reads the `go` line,
or a `toolchain` line if there is one), or an exact version such as `1.25.5`. A floating
`stable` means the version that tests your code changes on someone else's schedule, and a
CI failure appears on a day nobody touched the code.

### Pinning actions

`uses: some-org/some-action@v4` runs whatever commit the tag `v4` points to **today**. Tags
move, and a compromised maintainer account can move them to malicious code, which then runs
in every pipeline that trusts the tag, with those pipelines' secrets. Pin third-party actions
to a full 40-character commit SHA and keep the tag in a comment so humans can read it:

```yaml
- uses: some-org/some-action@0123456789abcdef0123456789abcdef01234567 # v4.2.0
```

To find the SHA for a tag: `git ls-remote https://github.com/some-org/some-action v4.2.0`, or
the release page. Dependabot and Renovate can keep SHA pins up to date. Actions under the
`actions/` and `github/` organisations are maintained by GitHub; many teams pin those too.

### Build on every change, push only from main

Building the image on a pull request proves the Dockerfile still works; pushing it would
publish unreviewed code and needs a write token the pull request shouldn't have. Make the
push the thing that's conditional, not the build:

```yaml
- id: img
  uses: docker/build-push-action@<sha> # vX
  with:
    context: .
    push: ${{ github.event_name == 'push' }}
    tags: registry.example.com/team/app:${{ github.sha }}
```

Registry login uses a secret or, for GitHub's own registry, `github.token` (with
`packages: write`). A password typed into the workflow is readable by everyone who can read
the repository, forever, in its history.

### Tags and digests

A **tag** is a name that points at an image and can be moved. `latest` is just a tag that
moves every time; an image called `app:latest` tells you nothing about which code is in it,
and "roll back to the previous latest" isn't a thing. Tag with the commit SHA
(`github.sha`): every image says which commit built it.

A **digest** (`sha256:...`) is the hash of the image manifest. It can't move: the same digest
is always the same bytes. `docker/build-push-action` exposes it as the step output `digest`,
so later steps and jobs can refer to `steps.img.outputs.digest`. Record it (a job output, the
job summary) so that whatever deploys next deploys exactly the image that was tested, by
digest. How a release pipeline then promotes that one digest through environments is
[10 l01](../../10-cicd-gitops/l01-pipeline-design/)'s subject.

### Checking a workflow without running it

You can't run GitHub Actions locally in full, but most mistakes are visible in the file:

- `actionlint` parses workflows and catches bad expressions, unknown inputs, shell problems
  (through shellcheck) and type errors.
- A review checklist, or a script that encodes one, answers "what happens on a pull request
  from a fork?" and "who can push?" from the YAML alone. The challenge grades your workflow
  that way.

## Try it

Look at an existing, public workflow critically. Pick any well-known Go project on GitHub
and open its `.github/workflows/` directory. For one workflow, write down:

1. Which events trigger it, and whether a fork's pull request runs any of it.
2. The token permissions each job ends up with (top level, then job level).
3. Every `uses:` line: tag or SHA?
4. Whether anything is pushed or published, and under which condition.

If you have `actionlint` installed (`go install github.com/rhysd/actionlint/cmd/actionlint@latest`
puts it in `$(go env GOPATH)/bin`), copy a workflow into a scratch directory under
`.github/workflows/`, run `actionlint` there, then break it on purpose: misspell
`github.event_name`, give `runs-on` a list where a string is expected, reference a step id
that doesn't exist. Read each message.

## Common mistakes

- **Integration tests silently skipped in CI.** `go test -short`, or the DSN variable isn't
  set, so tests that call `t.Skip` pass without running. The job is green and tests nothing.
- **`Error: dial tcp 127.0.0.1:3306: connect: connection refused`** in the first test: the
  service container wasn't healthy yet. Add a health check to `options`.
- **`denied: installation not allowed to Create organization package`** or
  `permission_denied: write_package` on push: the job lacks `packages: write`.
- **Every pull request pushes an image**: `push: true`.
- **The image job runs even when tests fail**: no `needs:` between the jobs.
- **`Unrecognized named-value: 'secret'`** from actionlint or GitHub: it's `secrets`.
- **A tag pin that "suddenly" changed behaviour**: the action's maintainers moved the tag.
- **Long-lived cloud keys stored as repository secrets.** Use OIDC federation (below).

## AWS ↔ GCP

Pushing to a cloud registry instead of `ghcr.io` changes only the login step. Both clouds
trust GitHub's OIDC tokens, so the workflow asks for `permissions: id-token: write` and
exchanges a short-lived token for cloud credentials, with no stored keys:

- **AWS:** `aws-actions/configure-aws-credentials` with `role-to-assume` (an IAM role whose
  trust policy names the repository and branch), then `aws-actions/amazon-ecr-login`; images
  go to `<account>.dkr.ecr.<region>.amazonaws.com/<repo>`. Turn on tag immutability on the
  ECR repository.
- **GCP:** `google-github-actions/auth` with `workload_identity_provider` and
  `service_account`, then `gcloud auth configure-docker <region>-docker.pkg.dev`; images go
  to Artifact Registry. Artifact Registry repositories can also forbid tag overwrites.

## Check yourself

1. A contributor opens a pull request from a fork. Which secrets can their code read in a
   `pull_request` workflow? In a `pull_request_target` workflow that checks out their branch?
2. Why should the job that runs `go test` not have `packages: write`, even if the same
   workflow pushes images?
3. Your integration tests call `t.Skip` when `TEST_DSN` is empty. CI is green. What two
   things in the workflow do you check before believing it?
4. What's the difference between pinning `actions/setup-go` to `v6` and to a commit SHA,
   and what attack does the SHA stop?
5. Why record the digest if the image is already tagged with the commit SHA?
6. Why build the image on pull requests at all if it isn't pushed?

<details>
<summary>Answers</summary>

1. None in `pull_request` (fork runs get no secrets and a read-only token). In
   `pull_request_target`, all the secrets the workflow references and a write-capable token,
   which is why checking out and running fork code there is dangerous.
2. The test job executes your code and every dependency's code, including test helpers and
   `init` functions. Anything that runs there could use the token. Least privilege keeps the
   write token in the one job that needs it.
3. That `go test` runs without `-short`, and that the job sets `TEST_DSN` (with a database
   service actually running). Then read the test output for `SKIP` lines.
4. A tag can be moved to any commit by whoever controls the repository; a SHA names one
   exact commit. The SHA stops a hijacked or retagged action from running new code in your
   pipeline.
5. A tag is mutable unless the registry enforces otherwise; the digest identifies the exact
   bytes and can't be repointed. Deploying by digest guarantees you run what was tested.
6. It catches a broken Dockerfile or build before merge, while the author is still looking,
   instead of on main after the merge.

</details>

## Further reading

- *Let's Go* (Alex Edwards) is the source of the app; CI is beyond the book.
- GitHub Docs: [Workflow syntax](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax),
  [Security hardening for GitHub Actions](https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions)
  (pinning, `pull_request_target`, untrusted input),
  [Controlling permissions for GITHUB_TOKEN](https://docs.github.com/en/actions/writing-workflows/choosing-what-your-workflow-does/controlling-permissions-for-github_token),
  [About service containers](https://docs.github.com/en/actions/use-cases-and-examples/using-containerized-services/about-service-containers),
  [OpenID Connect in cloud providers](https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect).
- [docker/build-push-action](https://github.com/docker/build-push-action) (inputs and the
  `digest` output), [actions/setup-go](https://github.com/actions/setup-go)
  (`go-version-file`).
- [actionlint](https://github.com/rhysd/actionlint).
- This course: [10 l01 Pipeline design](../../10-cicd-gitops/l01-pipeline-design/).
