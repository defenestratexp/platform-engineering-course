# l01 Pipeline design: stages, gates, artifacts and supply chain

By the end you can lay out a delivery pipeline for a service (what runs on a pull request,
what runs on merge, what a release promotes and how), build the artifact once and promote it
by digest, keep secrets and tokens scoped so a pull request from a stranger can't reach them,
pin what the pipeline runs, and read the same design in GitHub Actions, GitLab CI and Jenkins.

## Why it matters on a platform team

The pipeline is the most privileged automation most companies run: it can push images, change
production and read every secret the deploy needs, and it runs code that anyone can propose in
a pull request. Platform teams own the templates and reusable actions that hundreds of service
pipelines are built from, so one careless default (a broad token, a tag that moves, a trigger
that runs fork code with secrets) is copied into every repository at once.

## Concepts

### CI, continuous delivery, continuous deployment

Three terms that get blurred:

- **Continuous integration (CI):** every change is built and tested before it merges, so the
  main branch is always in a releasable state. The output is a verdict and, usually, an
  artifact.
- **Continuous delivery:** every change that passes CI *can* be released at any time by a
  routine, automated process; a person decides when.
- **Continuous deployment:** every change that passes the gates *is* released, with no person
  in the loop. The gates (tests, analysis, canaries) have to be good enough to stand in for
  that person.

[08 l06](../../08-terraform/l06-delivery-pipelines/) covered what a deployer needs that a
check job doesn't (credentials, reach, ordering). This lesson is about the shape of the whole
pipeline for an application.

### Stages and gates

A typical service pipeline:

```
pull request ──► lint, unit tests, build (no push), image scan  ──► required checks ──► merge
                                                                                         │
main ──► build once, push image, record digest ──► deploy staging ──► smoke/e2e ──► gate ──► deploy prod
```

A **stage** is a group of work; a **gate** is a condition that must hold before the next stage
starts. Gates come in three kinds:

- **Automatic:** tests pass, a scan finds nothing above a threshold, a canary's error rate stays
  under a limit (l04).
- **Manual:** someone approves. In GitHub Actions this is an **environment** with required
  reviewers; in GitLab a `when: manual` job or a protected environment; in Jenkins an `input`
  step.
- **Time or policy:** a change freeze, a deploy window, "staging must have run this exact
  version for an hour".

Put the cheap, fast checks first so a broken change fails in a minute, not after a 20-minute
integration suite.

### Build once, promote the artifact

The single most important rule: **the thing that reaches production is the exact thing that
was tested.** Rebuilding per environment breaks it, even from the same commit: base images
move, dependency resolution changes, build caches differ. A rebuilt "prod" image is a new,
untested artifact.

So the release builds once and every later stage refers to that build by an **immutable**
reference:

- A **tag** (`shop-api:prod`, `shop-api:1.4.2`) is a movable pointer. Someone can push a new
  image to the same tag, and a pull by tag then gets something else.
- A **digest** (`shop-api@sha256:3f1c...`) is the hash of the image manifest. It can only ever
  mean one image. Deploying by digest means staging and prod provably run the same bytes.

Tags are still useful for people (`1.4.2`, the commit SHA); the deploy should resolve and pin
the digest. Most build tools report the digest when they push: `docker/build-push-action`
exposes it as the step output `digest`; `docker buildx build --push --metadata-file m.json`
writes `containerimage.digest` into the file; `crane digest` and `docker buildx imagetools
inspect` look it up.

**Promotion** is then just "deploy digest D to the next environment", recorded somewhere
reviewable. In GitOps (l02-l04) it's a commit to the config repository that changes the
image reference for the next environment.

### Caching

Caches make pipelines fast; they must never change what gets built.

- **Dependency caches** (Go modules, npm) are keyed on the lock file hash
  (`hashFiles('**/go.sum')`), so a dependency change misses the cache.
- **Docker layer caches**: BuildKit can export and import cache to a registry or to the CI
  provider's cache (`cache-to: type=gha,mode=max`).
- A cache is input from a previous run, possibly from another branch. Don't restore caches
  written by untrusted pull requests into release builds (GitHub scopes caches by branch for
  this reason; a PR's cache can't be read by `main`).

### Secrets and tokens in CI

Three rules:

1. **No long-lived cloud keys.** The runner gets a short-lived OIDC token from the CI system,
   and the cloud trusts it for specific repositories, branches or environments (GCP Workload
   Identity Federation, AWS IAM roles with a web identity trust policy). 08
   [l06](../../08-terraform/l06-delivery-pipelines/) walks through the trust setup; in GitHub
   Actions the job needs `permissions: id-token: write` to request the token.
2. **The CI token is least-privilege.** GitHub gives every job a `GITHUB_TOKEN`. Its scopes come
   from `permissions:`; set the workflow default to `contents: read` and grant writes per job
   (`packages: write` on the job that pushes the image, `id-token: write` on the job that
   deploys). A job that sets `permissions:` gets **only** what it lists, so a deploy job with
   just `id-token: write` can no longer check out a private repository.
3. **Untrusted code never runs next to secrets.** A pull request from a fork is code written by
   a stranger. Anything it can execute (tests, build scripts, a `Makefile`) can read whatever
   secrets and tokens the job has.

That last rule is where most real incidents come from. GitHub Actions has two pull request
triggers:

| | `pull_request` | `pull_request_target` |
|---|---|---|
| Code checked out by default | the PR's merge commit | the **base** branch |
| Secrets for fork PRs | no | **yes** |
| `GITHUB_TOKEN` for fork PRs | read-only | **read/write** |

`pull_request_target` exists for jobs that need privileges but don't run the PR's code
(labelling, commenting). Checking out the PR head inside it (`ref: ${{
github.event.pull_request.head.sha }}`) and running anything from it hands a stranger your
secrets and a write token. Use `pull_request` for building and testing. If something truly
needs both, split it: an unprivileged `pull_request` workflow produces an artifact, and a
privileged `workflow_run` workflow consumes it as **data**, never executing it.

Interpolating event text into a shell (`run: echo "${{ github.event.pull_request.title }}"`) is
a separate injection hole: the title becomes part of the script. Pass it through `env:` and
quote the variable.

### Supply chain basics: pin what you run

`uses: some-org/some-action@v3` runs whatever commit the tag `v3` points to **today**. Tags are
mutable; if the action's repository is compromised, the attacker moves the tag and every
pipeline that runs next executes their code with that pipeline's secrets. This has happened
to widely used actions.

- Pin third-party actions to a **full 40-character commit SHA**, with the version in a comment:
  `uses: docker/login-action@<sha> # v3.4.0`. Dependabot and Renovate understand this format and
  open pull requests to bump both.
- First-party `actions/*` are lower risk, and many teams pin them too.
- The same applies to everything a pipeline pulls: base images by digest, tools by checksum,
  reusable workflows by SHA.
- A **composite action** (`runs: using: composite`) is a reusable bundle of steps; the actions
  *it* uses need pinning too, and it only passes values back if it declares `outputs:` that map
  to its steps' outputs.

### Concurrency

Two merges a minute apart start two release runs. Without coordination they race: the older
run can finish its deploy last and roll production *back*. Serialize deploys per environment:

```yaml
concurrency:
  group: deploy-production
  cancel-in-progress: false
```

`cancel-in-progress: true` is right for pull request checks (a new push makes the old run
pointless) and wrong for deploys (cancelling a deploy halfway leaves a half-rolled-out
environment). With `false`, GitHub keeps at most one pending run per group; a newer pending run
replaces an older pending one, which for deploys of "latest main" is what you want.

### Monorepos, path filters and required checks

In a monorepo you don't want to run every service's pipeline on every change, so you filter by
path. Branch protection's **required status checks** say "this check must pass before merge".
The two collide: a workflow skipped by a trigger-level `paths:` filter never reports a status,
and a required check that never reports leaves the pull request stuck on "Expected — Waiting
for status to be reported". Options that work:

- Filter **inside** the workflow: the workflow always runs, a first step works out what changed
  (`git diff --name-only`, or a paths-filter action) and later jobs or steps are skipped with
  `if:`. A job skipped by `if:` reports success.
- One small always-running "gate" job that is the required check, and `needs:` the conditional
  jobs.

### The same pipeline in three systems

| Concept | GitHub Actions | GitLab CI | Jenkins (declarative) |
|---|---|---|---|
| Pipeline file | `.github/workflows/*.yml` | `.gitlab-ci.yml` | `Jenkinsfile` |
| Stage / job | `jobs.<id>`, ordered by `needs:` | `stages:` + jobs, or `needs:` (DAG) | `stages { stage('x') { ... } }` |
| Pass a value on | job `outputs:` + `needs.<job>.outputs` | `artifacts:reports:dotenv` | variables in the same run, `stash`/`unstash` |
| Manual gate | environment with required reviewers | `when: manual`, protected environments | `input` step |
| Serialize deploys | `concurrency:` | `resource_group:` | `lock()` (Lockable Resources plugin), `disableConcurrentBuilds()` |
| Cloud auth without keys | OIDC, `id-token: write` | `id_tokens:` (OIDC) | OIDC via plugins, or the agent's workload identity |
| Fork PR safety | `pull_request` vs `pull_request_target` | MR pipelines from forks run in the fork's project by default | don't build untrusted PRs on agents with credentials |
| Reuse | composite actions, reusable workflows | `include:`, CI/CD components | shared libraries |

A GitLab equivalent of "build once, deploy the digest":

```yaml
stages: [build, staging, production]

build:
  stage: build
  script:
    - docker buildx build --push -t "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHA" --metadata-file meta.json .
    - echo "IMAGE_DIGEST=$(jq -r '."containerimage.digest"' meta.json)" >> build.env
  artifacts:
    reports:
      dotenv: build.env

deploy-staging:
  stage: staging
  resource_group: staging
  script: ./scripts/deploy.sh staging "$CI_REGISTRY_IMAGE@$IMAGE_DIGEST"

deploy-production:
  stage: production
  resource_group: production
  when: manual
  environment: production
  script: ./scripts/deploy.sh production "$CI_REGISTRY_IMAGE@$IMAGE_DIGEST"
```

## Try it

You need Python 3 with PyYAML, and optionally [actionlint](https://github.com/rhysd/actionlint).

1. Write a minimal release workflow that builds once and hands the digest to a deploy job.
   Check the job wiring with Python before any CI sees it:

   ```bash
   mkdir -p /tmp/pipe/.github/workflows && cd /tmp/pipe
   cat > .github/workflows/release.yml <<'YAML'
   name: release
   on:
     push:
       branches: [main]
   permissions:
     contents: read
   concurrency:
     group: release
     cancel-in-progress: false
   jobs:
     build:
       runs-on: ubuntu-latest
       permissions: {contents: read, packages: write}
       outputs:
         digest: ${{ steps.push.outputs.digest }}
       steps:
         - uses: actions/checkout@v4
         - id: push
           run: echo "digest=sha256:$(date +%s | sha256sum | cut -c1-64)" >> "$GITHUB_OUTPUT"
     deploy:
       needs: build
       runs-on: ubuntu-latest
       environment: staging
       steps:
         - run: echo "deploying ghcr.io/example/app@${{ needs.build.outputs.digest }}"
   YAML
   python3 - <<'PY'
   import yaml
   wf = yaml.safe_load(open(".github/workflows/release.yml"))
   print("triggers:", list(wf[True]))          # a bare `on:` key loads as True
   for name, job in wf["jobs"].items():
       print(f"{name:8} needs={job.get('needs')} perms={job.get('permissions', 'workflow default')}")
   PY
   ```

   Expect `triggers: ['push']`, and `deploy` listing `needs=build`. Note the `True`: YAML 1.1
   reads the bare word `on` as a boolean, which is why tools that parse workflows special-case
   it.

2. If you have actionlint, run it in `/tmp/pipe`. Then break things and read the errors: change
   `needs.build.outputs.digest` to `needs.build.outputs.sha` (actionlint reports the property
   isn't defined in the job's outputs), and delete `needs: build` (the `needs` context no
   longer has `build`).

3. Look up what a tag points to right now, the way you'd pin it:

   ```bash
   gh api repos/docker/login-action/commits/v3 --jq .sha     # needs the GitHub CLI
   git ls-remote https://github.com/docker/login-action refs/tags/v3   # or plain git
   ```

   For an annotated tag, `ls-remote` also lists a `^{}` line: that one is the commit.

## Common mistakes

- **`pull_request_target` plus a checkout of the PR head.** Fork code runs with secrets and a
  write token. Nothing in the UI warns you.
- **Secrets in workflow-level `env:`.** Every step of every job gets them, including steps that
  run code from the pull request.
- **`permissions: write-all`**, or no `permissions:` at all on a repository whose default is
  read/write.
- **Actions on tags or branches** (`@v3`, `@main`), including inside your own composite actions.
- **Rebuilding for production.** The prod image was never tested. It often shows up as "it
  worked in staging" bugs that nobody can reproduce from the staging image.
- **Deploying by tag.** Two deploys of `:latest` an hour apart can be two different images.
- **No concurrency group on deploys**, or `cancel-in-progress: true` on them.
- **Trigger-level `paths:` on a required check.** Docs-only pull requests can never merge.
- **A job-level `permissions:` that forgets `contents: read`**: checkout fails with
  `remote: Repository not found` on a private repository.

## AWS ↔ GCP

| | GCP | AWS |
|---|---|---|
| CI to cloud without keys | Workload Identity Federation (pool + provider trusting the CI issuer), `google-github-actions/auth` with `workload_identity_provider` | IAM OIDC identity provider + role trust policy (`token.actions.githubusercontent.com:sub`), `aws-actions/configure-aws-credentials` with `role-to-assume` |
| Registry, deploy by digest | Artifact Registry (`REGION-docker.pkg.dev/...@sha256:...`) | ECR (`ACCOUNT.dkr.ecr.REGION.amazonaws.com/...@sha256:...`); tag immutability setting |
| Managed pipelines | Cloud Build, Cloud Deploy (promotion between targets) | CodeBuild, CodePipeline |
| Provenance | Binary Authorization, SLSA provenance from Cloud Build | Signer, ECR image signing |

## Check yourself

1. What's the difference between continuous delivery and continuous deployment, and what has
   to be true of the gates before you can do the second?
2. Staging tested `shop-api:1.4.2`. The prod job ran `docker build -t shop-api:1.4.2` from the
   same commit and deployed it. Why is that not the image staging tested, and what should the
   prod job have used?
3. A workflow runs on `pull_request_target`, checks out the base branch, and runs a script
   that comments on the PR with a secret-backed bot token. Is that safe? What one change would
   make it unsafe?
4. Why is `cancel-in-progress: true` right for PR checks and wrong for production deploys?
5. A required check "ci / test" uses `on: pull_request: paths: [services/**]`. What happens to
   a pull request that only changes `docs/`, and how do you keep the path filtering?
6. Your composite action calls `docker/build-push-action`. The calling workflow wants the
   digest. What has to exist, in which file, for `needs.build.outputs.digest` to have a value?

<details>
<summary>Answers</summary>

1. Delivery: every passing change *can* be released by an automated process, and a person
   chooses when. Deployment: every passing change *is* released automatically. The gates must
   catch what that person would have caught: real tests, and production signals such as canary
   analysis with automatic rollback.
2. A rebuild is a new artifact: base images, dependencies and the build environment may have
   changed, and the digest will differ. The prod job should deploy the digest the release's
   single build produced (`image@sha256:...`), passed along from the build job.
3. Safe as described: it runs only base-branch code. It becomes unsafe the moment it checks out
   or executes anything from the PR head (a checkout with `ref: ...head.sha`, an install that
   runs the PR's package scripts, a `make` target from the PR).
4. A new push makes an old PR check run useless, so cancelling saves time and nothing is left
   half-done. A cancelled deploy can stop halfway through a rollout or a migration and leave the
   environment in a state nobody planned.
5. The workflow doesn't run, so the required check never reports and the PR waits forever.
   Remove the trigger-level filter and decide inside the workflow (a changes step, then `if:` on
   the expensive jobs), or make an always-running gate job the required check.
6. In `action.yml`: the build-push step needs an `id`, and the action needs an `outputs:` entry
   whose `value` is `${{ steps.<id>.outputs.digest }}`. In the workflow: the step that uses the
   action needs an `id`, and the build job needs `outputs: digest: ${{ steps.<id>.outputs.digest
   }}`; the deploy job must list the build job in `needs:`.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a release pipeline (two workflows and a composite
action) is up for review with a handful of design and security defects. Fix it so it builds
once, promotes a digest, and holds up to review. Graded offline by parsing the YAML.

## Further reading

- *Cloud Native DevOps with Kubernetes*, Domingus and Arundel (O'Reilly, 2nd ed.), Ch 14,
  "Continuous Deployment in Kubernetes".
- GitHub Actions: security hardening and the risk of `pull_request_target`:
  <https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions>
- GitHub Actions: controlling `GITHUB_TOKEN` permissions:
  <https://docs.github.com/en/actions/writing-workflows/choosing-what-your-workflow-does/controlling-permissions-for-github_token>
- GitHub Actions: OpenID Connect:
  <https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect>
- GitHub Actions: concurrency:
  <https://docs.github.com/en/actions/writing-workflows/choosing-what-your-workflow-does/control-the-concurrency-of-workflows-and-jobs>
- GitHub Actions: composite actions and their outputs:
  <https://docs.github.com/en/actions/sharing-automations/creating-actions/creating-a-composite-action>
- GitHub: required status checks and skipped workflows:
  <https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/collaborating-on-repositories-with-code-quality-features/troubleshooting-required-status-checks>
- GitLab CI/CD: `needs`, `resource_group`, dotenv artifacts:
  <https://docs.gitlab.com/ci/yaml/>
- Jenkins: pipeline syntax (`input`, `lock`, options):
  <https://www.jenkins.io/doc/book/pipeline/syntax/>
- `docker/build-push-action` outputs: <https://github.com/docker/build-push-action>
- SLSA framework (supply-chain levels): <https://slsa.dev/spec/v1.0/>
- actionlint: <https://github.com/rhysd/actionlint>
