# l05 challenge: orders-api's build and delivery configs

**Type:** break/fix, graded offline by a structure and platform-rule checker. **Time:** 1.5-2
hours. **Needs:** Python 3 with PyYAML (`python3 -c 'import yaml'`; install with
`pip install --user pyyaml` or your distro's `python3-yaml`). No GCP account, no network.

## The ticket

From the orders team:

> We copied our pipeline from an old service and moved to the platform's CI project. The
> trigger fails before running a step, and when we hacked around that the release went to a
> pipeline that doesn't exist. Security also flagged a token in the repo. And the registry bill
> is growing, so someone added a cleanup policy, but release-team says it deletes the images
> we roll back to. Can you make all four files right?

## Setup

```bash
./setup.sh
python3 tools/pipecheck.py          # every structural and platform-rule problem it finds
python3 tools/pipecheck.py -v       # plus each version the cleanup policy would delete
```

| Path | What it is |
|---|---|
| `work/cloudbuild.yaml` | **yours**: the Cloud Build config for pushes to main |
| `work/clouddeploy.yaml` | **yours**: the delivery pipeline and its targets |
| `work/skaffold.yaml` | **yours**: how Cloud Deploy renders and deploys |
| `work/cleanup-policy.json` | **yours**: the Artifact Registry cleanup policy for the `containers` repository |
| `work/app/` | the service: Dockerfile and Kubernetes manifests (don't change) |
| `platform.json` | the platform's facts: CI project, registry, build SA, private pool, secret, environments, execution SAs |
| `data/images.json` | the versions currently in the repository (synthetic) |
| `tools/pipecheck.py` | the checker `verify.sh` runs |

## The platform rules

**Build** (`cloudbuild.yaml`):

1. Structurally valid for Cloud Build: known fields only; unique step ids; `waitFor` names
   existing earlier steps; user substitutions start with `_`; every `$NAME` is a built-in or
   declared substitution (`$$NAME` for the shell).
2. Runs as the build SA in `platform.json`, in the private pool, with logging set so a
   user-specified SA is accepted.
3. No secrets in the file. The npm token comes from Secret Manager (`platform.json`) through
   `availableSecrets` and `secretEnv`.
4. One image, built after tests pass, tagged with the commit (`$COMMIT_SHA` or `$SHORT_SHA`),
   pushed to the Artifact Registry repository in `platform.json`, and listed under `images:`.
5. A release created with `gcloud deploy releases create` *after* the push, with a valid
   release name, the right pipeline and region, and `--images` pointing at the image the build
   pushed.

**Deliver** (`clouddeploy.yaml`, `skaffold.yaml`):

1. One `DeliveryPipeline` named as in `platform.json`, stages dev → staging → prod, each
   stage's target defined and each Skaffold profile it names defined in `skaffold.yaml`.
2. Each target points at its environment's cluster with the full
   `projects/P/locations/L/clusters/C` name, renders and deploys as that environment's
   execution SA, and requires approval exactly where `platform.json` says.
3. `skaffold.yaml` lists manifests that exist (paths relative to `work/`) and deploys with
   kubectl.

**Retain** (`cleanup-policy.json`), for every package in the repository:

- the 5 newest versions are always kept;
- any version with a tag starting `release-` is always kept;
- otherwise, untagged versions older than 14 days are deleted, and anything older than 90
  days is deleted;
- everything else is kept.

The checker simulates Artifact Registry's rule (a version goes if a Delete policy matches and
no Keep policy does) over `data/images.json`. Supported here: `action.type`; `condition` with
`tagState`, `tagPrefixes`, `packageNamePrefixes`, `versionNamePrefixes`, `olderThan`,
`newerThan` (durations like `14d`); `mostRecentVersions` with `keepCount` and optional
`packageNamePrefixes`.

## What this does and doesn't check

`pipecheck.py` reads the files the way the services would and applies the rules above. It
**doesn't run anything**: no build, no deploy, no API. A config that passes can still fail
for reasons only a real project shows (IAM, an API not enabled, a pool that doesn't exist).
Where the real services' rules are more detailed than the checker's, the docs win.

## Done when

`./verify.sh` prints PASS: the checker finds nothing, and the cleanup policy deletes exactly
the versions the retention rules allow, no more and no fewer.

## Rules

- No AI assistance. The lesson and the Cloud Build, Cloud Deploy and Artifact Registry docs
  are your references.
- Don't edit `tools/`, `platform.json`, `data/` or `work/app/`.
- In `MY-NOTES.md`, write each bug, what the real service would have done with it (failed
  before running, failed at a step, or worked and done harm), and the fix.

## Clean up

```bash
./teardown.sh
```
