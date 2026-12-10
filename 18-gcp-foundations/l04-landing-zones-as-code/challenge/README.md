# l04 challenge: a project factory that keeps to its stage

**Type:** break/fix and build-to-contract, graded offline with Terraform. **Time:** 2-3 hours.
**Needs:** Python 3, Terraform 1.9+ (if it isn't on your PATH, `setup.sh` downloads a pinned
1.17.2 into `.cache/` once, checked against its SHA-256; that download is the only network
access, and nothing else is fetched: the configuration uses no providers).

## The ticket

From the platform lead:

> The project factory someone wrote last quarter "works": every request gets a project. The
> audit found it creates folders it doesn't own, hard-codes the old billing account, gives
> owners Editor and the deployer Owner, lets CI impersonate every SA in every project, grants
> Network User on the whole host project, and happily accepts a project ID the API will
> reject. Billing moved accounts last week and the org stage re-created the folders, so it's
> also wrong right now. Bring it up to the contract below.

## Setup

```bash
./setup.sh                    # terraform (pinned download if needed), starter/ -> work/, init
terraform -chdir=work plan    # use the path setup.sh printed if terraform isn't on PATH
```

| Path | What it is |
|---|---|
| `requests/` | three project requests, one YAML file each |
| `stage-outputs/org.json`, `network.json` | what stages 1-org and 3-networks export: prefix, billing account, folders, CI service account, Shared VPC host and subnets |
| `work/` | **yours**: the root module and `modules/project-factory/` |
| `spec/heldout-requests/`, `spec/stage-outputs-alt/` | more requests and different stage outputs, used by `verify.sh` |
| `spec/invalid-requests/` | requests the factory must refuse |
| `tools.sh` | finds or downloads terraform |

## The contract

**The root module** takes two variables, `requests_dir` and `stage_outputs_dir` (absolute
paths, or relative to the root module; defaults `../requests` and `../stage-outputs`), makes
one project per `*.yaml` file in `requests_dir`, and has an output `projects`: a map from the
request's file name (without `.yaml`) to `{project_id, deployer_email}`.

**Every GCP resource is modelled** as a `terraform_data` resource whose `input` is
`{type = "<google resource type>", args = {...}}`. There must be no other resources and no
providers. Per request, exactly these, and nothing else:

| `type` | How many | `args` |
|---|---|---|
| `google_project` | 1 | `project_id`, `name`, `folder_id`, `billing_account`, `labels`, `auto_create_network = false`, `deletion_policy` |
| `google_project_service` | 1 per API | `project`, `service`, `disable_on_destroy = false` |
| `google_service_account` | 1 | `project`, `account_id = "deployer"`, `display_name = "Deployer for <project_id>"` |
| `google_project_iam_member` | 1 per role and member | `project`, `role`, `member` |
| `google_service_account_iam_member` | 1 | `service_account_id`, `role`, `member` |
| `google_compute_shared_vpc_service_project` | 1 if the request has `network` | `host_project`, `service_project` |
| `google_compute_subnetwork_iam_member` | 1 per member, if `network` | `project` (the host), `region`, `subnetwork` (the name), `role`, `member` |
| `google_billing_budget` | 1 | `billing_account`, `display_name = "<project_id>-budget"`, `project = "projects/<project_id>"`, `amount_usd`, `thresholds = [0.5, 0.9, 1.0]` |

The values:

- **project_id** is `<prefix>-<team>-<app>-<env short>`, env short `prd`, `npd` or `sbx`;
  **name** is `<team>-<app>-<env>`. Prefix, billing account, folders (by env), CI service
  account and host project all come from the stage outputs: nothing hard-coded.
- **labels**: `team`, `app`, `env`, `cost-center` (from `cost_center`) and
  `managed-by = "project-factory"`.
- **deletion_policy**: `PREVENT` for prod, `DELETE` otherwise.
- **APIs**: `iam.googleapis.com`, `logging.googleapis.com`, `monitoring.googleapis.com`, plus
  `compute.googleapis.com` if the request has a network, plus the request's `apis`; each once.
- **Project IAM**: the owners group (`group:<owners_group>`) gets
  `roles/container.viewer`, `roles/logging.viewer`, `roles/monitoring.viewer` in prod;
  `roles/container.developer`, `roles/logging.viewer`, `roles/monitoring.viewer` in nonprod;
  the nonprod set plus `roles/storage.admin` in sandbox. The deployer SA
  (`serviceAccount:deployer@<project_id>.iam.gserviceaccount.com`) gets
  `roles/container.developer`.
- **CI impersonation**: on the deployer SA (`service_account_id =
  "projects/<project_id>/serviceAccounts/<deployer email>"`), role
  `roles/iam.serviceAccountTokenCreator`, member `serviceAccount:<ci_service_account>`.
- **Shared VPC**: attach to the host; `roles/compute.networkUser` on the requested subnet for
  the deployer SA, and also for the owners group outside prod. `region` comes from the
  network stage's outputs.

**Refuse**, with a variable validation or a precondition (not a crash): an `env` other than
`prod`, `nonprod`, `sandbox`; a project ID that isn't 6-30 characters of lowercase letters,
digits and hyphens starting with a letter; a subnet that doesn't exist or belongs to another
environment; a sandbox budget over 500 USD.

## Done when

`./verify.sh` prints PASS. It checks `terraform fmt`, `init` and `validate`, then plans a copy
of `work/` over the visible and held-out requests **with the alternative stage outputs**,
compares every modelled resource with the contract and checks the output, and finally plans
each invalid request on its own and expects a deliberate failure.

## Rules

- No AI assistance. The lesson, the Terraform docs and 08's lessons are your references.
- Keep the factory reusable: everything that varies comes from the request or the stage
  outputs.
- In `MY-NOTES.md`, list each audit finding and the change that fixes it, and why the stage
  must not model folders.
- Don't edit `verify.sh`, `tools.sh`, `requests/`, `stage-outputs/` or `spec/`.

## Clean up

```bash
./teardown.sh        # removes work/; .cache/ (the pinned terraform, if downloaded) is kept
```
