# l06 challenge: lifted and shifted

**Type:** break/fix to a contract, graded offline on a Terraform plan. **Time:** 1.5-2
hours. **Needs:** Python 3, Terraform 1.9+ (if it isn't on your PATH, `setup.sh` downloads
a pinned 1.17.2 into `.cache/`, checked against its SHA-256), and network once for the
Google provider 8.12.0 (about 100 MB, cached in `.cache/plugins/`).

**No cloud account, no cost.** The provider is configured with a fake access token, so
`terraform plan` works without credentials and `terraform apply` can only fail. Never try
to apply this configuration anywhere.

## The ticket

> **CLOUD-2406** · Priority: high
>
> The wiki platform moved from the data centre to GCP as-is (`work/main.tf`). The zero
> trust review before go-live lists, in short: the wiki is open to the whole domain and
> "trusted devices" means "office IP ranges"; SSH is open to the internet; pods use a
> service account key and the nodes' identity; the data perimeter has never been
> enforced; any GitHub repository in the world can deploy; and Binary Authorization admits
> everything. Bring the configuration up to the contract below before anything is
> applied.

## Setup

```bash
./setup.sh                        # terraform (pinned download if needed), starter/ -> work/, init
terraform -chdir=work plan        # or the path setup.sh printed
```

| Path | What it is |
|---|---|
| `work/main.tf` | **yours**: the platform's resources |
| `work/lab.tf` | provider, pinned version, fake token, input variables. **Don't edit it.** |
| `tools.sh` | finds or downloads terraform |

Use the variables (`var.project_id`, `var.project_number`, `var.data_project_number`,
`var.access_policy_id`, `var.ci_repository`, `var.region`); `verify.sh` plans with a second
set of values to catch anything hard-coded. You may add, remove and rename resources in
`work/` (other `.tf` files are fine), but keep everything in the root module.

## The contract

**People to the wiki**

- The access level `accessPolicies/<policy>/accessLevels/corp_device` trusts devices for
  their posture, not their network: no IP ranges; every condition requires a company-owned
  device, a screen lock and an encrypted disk (`ENCRYPTED` only).
- `roles/iap.httpsResourceAccessor` on the backend service `wiki-backend` goes only to
  `group:wiki-users@example.com`, and only with an IAM condition requiring that access
  level (`"<access level name>" in request.auth.access_levels`).
- Nothing anywhere is granted to `allUsers`, `allAuthenticatedUsers` or a `domain:`.
- No ingress firewall rule allows `0.0.0.0/0`. SSH (`tcp:22`) is allowed only from IAP's
  TCP forwarding range `35.235.240.0/20`, and that rule exists.

**Workloads to data**

- The cluster has Workload Identity Federation for GKE (`<project_id>.svc.id.goog`), and
  every node pool runs the GKE metadata server.
- No service account keys.
- The bucket `<project_id>-wiki-pages` is readable (`roles/storage.objectViewer`) by the
  wiki's Kubernetes ServiceAccount `wiki/wiki` through Workload Identity (directly as a
  principal, or through a Google service account only that KSA can impersonate), and not
  by the nodes' service account.
- An **enforced** service perimeter (not only a dry-run spec) restricts
  `storage.googleapis.com` around `projects/<data_project_number>`.

**CI to deploys**

- The workload identity pool provider for GitHub (`https://token.actions.githubusercontent.com`)
  accepts tokens only from `var.ci_repository` on `refs/heads/main`. `verify.sh` evaluates
  your `attribute_condition` against sample tokens (that repository on main, on another
  branch and on a pull request; another repository of the same owner; a repository whose
  name merely starts with yours; the same name under another owner).
- The service account `wiki-deployer` may be used only by the pool's principal set for
  `attribute.repository/<ci_repository>`.

**What runs**

- Every Binary Authorization admission rule is `REQUIRE_ATTESTATION` and
  `ENFORCED_BLOCK_AND_AUDIT_LOG`, requiring the attestor
  `projects/<project_id>/attestors/built-by-ci`; no allowlist patterns;
  `global_policy_evaluation_mode = "ENABLE"`.
- The cluster enforces the project's policy (`PROJECT_SINGLETON_POLICY_ENFORCE`).

**The CEL subset `verify.sh` understands** (for `attribute_condition`): string literals in
single or double quotes, `assertion.<claim>`, `==`, `!=`, `&&`, `||`, `!`, parentheses,
`x in ["a", "b"]`, `x.startsWith("...")` and `x.endsWith("...")`. Google's CEL supports
much more; stick to these here.

## Done when

`./verify.sh` prints PASS. It runs `terraform fmt -check`, `init` and `validate`, plans with
the default variables and with an alternative set, reads both plans (`terraform show
-json`) and checks every point above. It never reads your HCL.

## Rules

- No AI assistance. The lesson, the Google provider's docs on the Terraform Registry and
  the Google Cloud docs linked in the lesson are your references.
- Never run `terraform apply` with this configuration, and never give the provider real
  credentials.
- In `MY-NOTES.md`, for each finding, write the attack it enables in one sentence.

## Clean up

```bash
./teardown.sh        # removes work/.terraform and generated files; your .tf files and .cache/ stay
```
