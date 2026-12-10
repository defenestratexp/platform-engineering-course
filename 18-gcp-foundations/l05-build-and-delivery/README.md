# l05 Build and delivery on GCP: Artifact Registry, Cloud Build, Cloud Deploy

By the end you can set up an Artifact Registry repository with retention and scanning, write a
`cloudbuild.yaml` that builds once with a least-privilege identity and no secrets in the
config, describe a Cloud Deploy pipeline that promotes one release through environments with
approval, and explain where Binary Authorization fits.

## Why it matters on a platform team

A GKE platform's golden path ends in a deploy, and on GCP the managed services for it are
Artifact Registry, Cloud Build and Cloud Deploy. Even where teams use GitHub Actions or Argo
CD, images live in Artifact Registry and something has to run with an identity that can push
them and deploy them. Those identities, and the repository settings, are platform decisions
with security consequences. [10 l01](../../10-cicd-gitops/l01-pipeline-design/) covers
pipeline design in general and [11 l03](../../11-devsecops/l03-supply-chain/) signing and
provenance; this lesson is the GCP implementation.

## Concepts

### Artifact Registry

**Artifact Registry** (AR) stores container images and language packages in **repositories**,
each with a format (Docker, Maven, npm, Python, Apt, Yum, Go and others; Helm charts go in
Docker repositories as OCI artifacts), a location, and its own IAM policy. Container Registry
(`gcr.io`) was its predecessor and has been shut down; `gcr.io` names can be served by AR
repositories, which is why you'll still see them in old configs.

Image names follow the location and repository:

```text
us-central1-docker.pkg.dev/exm-ci/containers/orders-api:4f2a9c0d1e7b...
LOCATION    -docker.pkg.dev/PROJECT/REPOSITORY/IMAGE:TAG
```

Platform decisions per repository:

- **Mode.** *Standard* holds what you push. *Remote* proxies and caches an upstream (Docker
  Hub, Maven Central, PyPI), so builds don't depend on the internet or hit upstream rate
  limits. *Virtual* puts one name in front of several repositories, so clients see one
  endpoint while you control order and source.
- **IAM per repository.** `roles/artifactregistry.reader` to pull (node and workload SAs),
  `writer` to push (only the build SA), `repoAdmin` for the platform. Granting at the
  repository instead of the project keeps one team's pushes out of another's images.
- **Immutable tags.** A repository setting that refuses to move a tag once pushed. With it,
  `:4f2a9c0` always means the same digest; without it, only the digest does.
- **Vulnerability scanning.** Artifact Analysis can scan images on push and keep rescanning
  them for a period afterwards as new CVEs appear (check the current docs for which
  package types and how long). Results attach to the image as occurrences that other tools
  (Binary Authorization, Security Command Center) can read.
- **Cleanup policies.** Rules that delete old versions on a schedule. A version is deleted if
  it matches any `Delete` policy and no `Keep` policy, so *Keep wins*. Conditions match on tag
  state, tag prefixes, package and version name prefixes, and age; `mostRecentVersions` keeps
  the newest N per package. Policies can run in dry-run mode, which logs what would go.

```json
[
  {"name": "delete-old-untagged", "action": {"type": "Delete"},
   "condition": {"tagState": "UNTAGGED", "olderThan": "30d"}},
  {"name": "keep-newest", "action": {"type": "Keep"},
   "mostRecentVersions": {"keepCount": 10}}
]
```

```bash
gcloud artifacts repositories create containers --repository-format=docker \
    --location=us-central1 --project=exm-ci --immutable-tags
gcloud artifacts repositories set-cleanup-policies containers --location=us-central1 \
    --project=exm-ci --policy=cleanup-policy.json --dry-run
gcloud auth configure-docker us-central1-docker.pkg.dev
```

Check the policy reference for the exact duration format and field names before you rely on
them; the challenge uses `30d`-style durations.

### Cloud Build

A build is a list of **steps**. Each step runs a container image (a *builder*: `docker`,
`gcloud`, `node:22`, anything) with arguments, in a shared `/workspace` that carries files
between steps. What the config controls:

- **Order.** By default a step waits for every step before it. `waitFor: [id, ...]` waits for
  just those; `waitFor: ["-"]` starts at once. A typo in an id is an error, and a missing
  `waitFor` on a fan-out silently serialises the build.
- **Substitutions.** Built-ins such as `$PROJECT_ID`, `$BUILD_ID`, `$LOCATION`, and for
  triggered builds `$COMMIT_SHA`, `$SHORT_SHA`, `$BRANCH_NAME`. User-defined ones must start
  with an underscore (`_REGION`). A `$NAME` that matches neither fails the build (unless you
  loosen it with `options.substitutionOption`), so a shell variable inside a step is written
  `$$NAME`.
- **Secrets.** `availableSecrets.secretManager` maps a Secret Manager version to an
  environment variable; a step lists it in `secretEnv` and reads it as `$$NAME` (from a
  shell entrypoint). A token written into `env` is in the repository and in the build log.
- **`images:`** lists images Cloud Build pushes **after every step has finished** and records
  in the build's results with their digests (and, for supported setups, build provenance).
  Because the push happens at the end, a step that deploys the image during the build needs
  an explicit `docker push` step before it.
- **Identity.** Builds run as a service account. Older projects used a legacy Cloud Build SA
  with broad project rights; Google has changed the default for new projects more than once,
  so don't depend on it. Set `serviceAccount:` to a dedicated SA per pipeline with only what it
  needs (push to one repository, create releases in one delivery pipeline, act as one
  execution SA). With a user-specified SA you must also say where logs go
  (`options.logging: CLOUD_LOGGING_ONLY` or a `logsBucket`).
- **Where it runs.** The default pool runs on Google-managed workers with internet access but
  no route into your VPC. **Private pools** run in a Google-managed network peered to yours, so
  builds can reach private GKE control planes, internal artifact mirrors, on-prem, and
  services inside a VPC-SC perimeter (l03), and you can turn off their public egress.

**Triggers** start builds from repository events (push to a branch, a tag, a pull request),
manually, or from Pub/Sub. Each trigger names its config file and service account. A trigger
on pull requests from forks runs untrusted code: give it an SA that can't push or deploy, or
require approval before it runs.

```bash
gcloud builds submit --config=cloudbuild.yaml --substitutions=COMMIT_SHA=$(git rev-parse HEAD) .
gcloud builds list --limit=5 --project=exm-ci
gcloud builds log BUILD_ID --project=exm-ci
```

### Cloud Deploy

**Cloud Deploy** promotes one immutable **release** through a sequence of environments:

| Object | What it is |
|---|---|
| **DeliveryPipeline** | the ordered stages (`serialPipeline.stages[]`), each naming a target and Skaffold profiles |
| **Target** | where a stage deploys: a GKE cluster (`projects/P/locations/L/clusters/C`), Cloud Run, others; whether it needs approval; which SA renders and deploys |
| **Release** | the rendered manifests for every target, created once from a Skaffold config and image references, then never changed |
| **Rollout** | one release deployed to one target; can wait for approval, be retried, rolled back |

The flow: CI builds and pushes the image, then runs
`gcloud deploy releases create rel-$SHORT_SHA --delivery-pipeline=orders-api --region=us-central1 --images=orders-api=IMAGE:TAG`.
Cloud Deploy renders the manifests for every target with Skaffold (profiles pick per-target
overlays), and rolls out to the first stage. Promotion to the next stage is a command, a
button, or an automation rule; a target with `requireApproval: true` waits for someone with
`roles/clouddeploy.approver`.

```bash
gcloud deploy apply --file=clouddeploy.yaml --region=us-central1 --project=exm-ci
gcloud deploy releases promote --release=rel-4f2a9c0 --delivery-pipeline=orders-api --region=us-central1
gcloud deploy rollouts approve rel-4f2a9c0-to-prod-0001 --release=rel-4f2a9c0 \
    --delivery-pipeline=orders-api --region=us-central1
```

Platform rules that matter here:

- **One execution SA per environment**, set in each target's `executionConfigs` for `RENDER`
  and `DEPLOY`. The prod SA can deploy to the prod cluster; nothing else can. The build SA
  only needs to create releases and to act as (`iam.serviceAccounts.actAs`) those SAs.
- **Build once, promote the artifact.** The release pins image references. Prod runs the same
  image staging tested, not a rebuild.
- **Approvals on prod targets**, with approvers who aren't the people who wrote the change.
- **Names**: releases, targets and pipelines are lowercase letters, digits and hyphens,
  starting with a letter, up to 63 characters. `release_$BUILD_ID` fails.
- Canary and blue/green strategies, deploy verification, and automatic promotion exist; check
  the current docs for what each supports on GKE before designing around them.

### Binary Authorization, in one section

**Binary Authorization** is admission control for GKE (and Cloud Run): a policy decides
whether an image may run. Rules can allow or deny everything, or require **attestations**:
signed statements from **attestors** ("built by our pipeline", "passed the vulnerability
gate", "approved by QA") over the image *digest*. A cluster can have stricter rules than the
default. It closes the gap where an image is pushed by hand or pulled from somewhere else and
never went through the pipeline. Roll it out in dry-run mode first; deployments by tag
instead of digest, and system images, are the usual first casualties. Break-glass exists, and
is logged.

## Try it

```bash
cd challenge && ./setup.sh
python3 tools/pipecheck.py
```

Read the first three problems before changing anything. Then answer from the starter
`cloudbuild.yaml` alone:

1. In what order do the four steps run, and which one starts immediately?
2. Which image does the release step deploy, and has it been pushed when the step runs?
3. What would the build log show for the `test` step's environment?

And from `clouddeploy.yaml`: write the promotion order the stages *actually* give, and which
identity deploys to prod. Then list what the cleanup policy would delete:

```bash
python3 tools/pipecheck.py -v | grep -c 'delete base-node'
```

and say why `base-node`'s newest versions are at risk.

## Common mistakes

- **Deploying `:latest`.** Nobody can tell what's running or roll back to "the previous
  latest". Tag by commit, deploy by digest where you can.
- **Relying on `images:` to push before a deploy step.** It pushes after all steps.
- **`$VAR` meant for the shell** in a step, failing substitution. Use `$$VAR`.
- **User substitutions without the underscore** (`REGION`): rejected.
- **Tokens in `env`.** Use Secret Manager through `availableSecrets`.
- **The build running as a broad default SA**, which can then deploy anywhere and read every
  secret in the project.
- **One SA for build, render and deploy in every environment.** A dev pipeline bug becomes a
  prod incident.
- **Stage order that skips staging**, or a stage pointing at a target name that doesn't exist.
- **A cleanup policy with no Keep rule for releases** or scoped to some packages only; the
  base image you roll back to is gone.
- **Default pool builds that need to reach a private cluster**: they time out. Use a private
  pool.

## AWS ↔ GCP

| Concern | Google Cloud | AWS |
|---|---|---|
| Image registry | Artifact Registry (Docker and package formats, remote and virtual repos) | ECR (images and OCI artifacts; pull-through cache), CodeArtifact for packages |
| Registry access | IAM on the repository | repository policy + IAM |
| Scanning | Artifact Analysis (on push, continuous for a period) | ECR basic or enhanced scanning (Inspector) |
| Retention | cleanup policies (Keep wins) | lifecycle policies (rule priority order) |
| Build service | Cloud Build (steps as containers, triggers, private pools) | CodeBuild (buildspec phases, VPC builds) |
| Build identity | user-specified SA per trigger | CodeBuild service role |
| Release orchestration | Cloud Deploy (pipelines, targets, releases, rollouts, approvals) | CodePipeline + CodeDeploy (EKS often via Argo CD or Flux instead) |
| Deploy-time admission | Binary Authorization | no managed equivalent for EKS; Kyverno or OPA Gatekeeper with image signature verification (Notation, Cosign) |

## Check yourself

1. A step needs a shell variable `$HOME` and the build fails with an "invalid substitution"
   error. Why, and what's the fix?
2. Why might a deploy step fail to find an image that's listed under `images:` in the same
   config?
3. A build runs as a user-specified SA and Cloud Build rejects the config before running it.
   What's the likely missing setting?
4. What should the build SA be allowed to do in a Cloud Build + Cloud Deploy setup, and what
   should it not?
5. A cleanup policy has a Delete for anything older than 30 days and a Keep for tags starting
   `release-`. Is a 200-day-old version tagged `release-1.4.0` deleted? Why?
6. Name two reasons a build needs a private pool.

<details>
<summary>Answers</summary>

1. Cloud Build treats `$HOME` as a substitution and there's no such built-in or `_` variable.
   Write `$$HOME` so the shell sees `$HOME`.
2. `images:` are pushed after every step has finished, so during the build the image exists
   only in the local Docker daemon. Push it in an explicit step before the deploy step.
3. Logging configuration: with a user-specified SA, set `options.logging` to
   `CLOUD_LOGGING_ONLY` (or `NONE`) or give a `logsBucket`.
4. Push to its one repository, create releases in its delivery pipeline, act as the execution
   SAs it hands work to, read its own secrets. Not: deploy to clusters directly, read other
   teams' secrets, administer IAM or the repository.
5. No. A version is deleted only if a Delete policy matches and no Keep policy does; the Keep
   matches.
6. Reaching private resources (a private GKE control plane, internal mirrors, on-prem
   systems over VPN/Interconnect), and running inside a VPC Service Controls perimeter or with
   controlled egress (no public internet from builds).

</details>

## The challenge

[challenge/](challenge/): the orders-api repository's `cloudbuild.yaml`, `clouddeploy.yaml`,
`skaffold.yaml` and Artifact Registry cleanup policy all "look fine" and none would work as
intended: an undeclared substitution, a plaintext token, `gcr.io` and `:latest`, a release
that deploys before the push, stages in the wrong order, one SA everywhere and a cleanup policy
that eats release images. Fix them until a checker that knows the services' structural rules
and the platform's rules passes, and the cleanup policy deletes exactly what the retention
rules allow. It checks configuration, not execution: nothing is built or deployed.

## Optional: on a real project ☁

Not graded. Needs a project with billing and the Artifact Registry, Cloud Build and Cloud
Deploy APIs enabled. Cost: a few build-minutes (a free tier applies at the time of writing)
and storage for one small image; Cloud Deploy charges per active pipeline beyond a free
allowance (check current pricing). No cluster needed for steps 1-3.

1. Create a Docker repository and a dedicated build SA with `artifactregistry.writer` on that
   repository only.
2. Submit a small build with your fixed `cloudbuild.yaml` (drop the private pool and the
   release step, or create them too), passing `COMMIT_SHA` as a substitution, and check the
   image and its digest in the build results.
3. Set the cleanup policy with `--dry-run` and read what it would delete in Cloud Logging.
4. Teardown: delete the repository, the SA, and the build logs bucket if you created one; for
   Cloud Deploy, `gcloud deploy delete --file=clouddeploy.yaml --region=us-central1 --force`.

## Further reading

- *Google Cloud for DevOps Engineers* (Madamanchi): ch 6 (Cloud Build: builders, the config,
  step ordering, triggers, the build identity, logs, speeding builds up; written for Container
  Registry, so read it with Artifact Registry in mind).
- *Official Google Cloud Certified Professional Cloud Security Engineer Exam Guide*, 2nd ed.
  (Chowdhary, Kulkarni): ch 13 (CI/CD security, explicit trust and attestations, Binary
  Authorization).
- Artifact Registry: <https://cloud.google.com/artifact-registry/docs/overview>, cleanup
  policies: <https://cloud.google.com/artifact-registry/docs/repositories/cleanup-policy>
- Cloud Build config schema: <https://cloud.google.com/build/docs/build-config-file-schema>,
  substitutions: <https://cloud.google.com/build/docs/configuring-builds/substitute-variable-values>,
  secrets: <https://cloud.google.com/build/docs/securing-builds/use-secrets>, private pools:
  <https://cloud.google.com/build/docs/private-pools/private-pools-overview>
- Cloud Deploy concepts: <https://cloud.google.com/deploy/docs/terminology>, configuration
  schema: <https://cloud.google.com/deploy/docs/config-files>
- Binary Authorization: <https://cloud.google.com/binary-authorization/docs/overview>
