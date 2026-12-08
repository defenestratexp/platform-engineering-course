# l26 challenge: review and fix the push pipeline's Terraform

**Type:** fix to a contract. **Time:** about 2 hours. **Needs:** Terraform 1.9+, Python 3,
network access to the Terraform registry the first time (to download the google provider).
**No cloud account**: the grade comes from an offline plan. An optional real deploy is at
the end (**☁ optional, validate-only**).

A teammate wrote the Terraform for l25's push handler. It applies, and messages arrive,
so they've asked for a quick approval. Since then the security team has flagged the service
as reachable from the internet, a malformed message has been retried for days, and nobody
can say what the service can do with its credentials. Review `starter/infra/main.tf` and
make it meet the contract.

## Setup

```bash
./setup.sh                 # copies starter/ to work/ (git-ignored). Work only in work/infra/.
cd work/infra
terraform init -backend=false
```

| File | What it is |
|---|---|
| `versions.tf` | provider requirements and the provider block (with `course` labels on everything). **Provided; don't change it** |
| `variables.tf` | `project_id`, `project_number`, `region`, `image`, `downstream_url`. **Provided; don't change it** |
| `main.tf` | the draft: **your work**. Add other `.tf` files (outputs, ...) as you like |

## The contract

One flat root module (no `module` blocks) and **no data sources**: the plan must be
computable from the configuration alone. Every resource is in `var.project_id`; nothing
hard-codes a project, a project number or an image.

**The service.** Exactly one `google_cloud_run_v2_service`:

- the container image is `var.image`;
- it runs as a service account created in this configuration (the **runtime** account);
- `deletion_protection = false` (this is a lab: `terraform destroy` must work);
- scales to zero (`min_instance_count` 0 or unset) and at most 10 instances
  (`max_instance_count` 1-10);
- an explicit request `timeout` of at most 300 s.

**Who can call it.** Exactly one `google_cloud_run_v2_service_iam_member` granting
`roles/run.invoker` on the service (its `name` referencing the service), to a **push**
service account created in this configuration, different from the runtime account. The
push account has no project-level roles; the runtime account has none except, if you want
them, `roles/logging.logWriter`, `roles/monitoring.metricWriter` and `roles/cloudtrace.agent`.

**IAM everywhere.** No `allUsers` or `allAuthenticatedUsers`; no basic roles (owner,
editor, viewer); no authoritative `*_iam_binding` or `*_iam_policy` resources;
`roles/run.invoker` never granted at project level.

**The push subscription.** Exactly one subscription with a `push_config`:

- its `topic` references a `google_pubsub_topic`;
- `push_endpoint` comes from the service's `uri`;
- `push_config.oidc_token` signs requests as the push account;
- `ack_deadline_seconds` at least the service's timeout, at most 600;
- a `dead_letter_policy` whose `dead_letter_topic` references a **second** topic, with
  `max_delivery_attempts` between 5 and 10;
- a `retry_policy` with `minimum_backoff` at least `10s` and `maximum_backoff` at most
  `600s`;
- `expiration_policy { ttl = "" }` (never expires).

**Dead letters land somewhere.** The dead-letter topic has a pull subscription (no
`push_config`) that keeps messages at least 7 days. The Pub/Sub service agent,
`service-<var.project_number>@gcp-sa-pubsub.iam.gserviceaccount.com`, has
`roles/pubsub.publisher` on the dead-letter topic (`google_pubsub_topic_iam_member`) and
`roles/pubsub.subscriber` on the push subscription (`google_pubsub_subscription_iam_member`).

## Done when

```bash
cd ../..          # back to challenge/
./verify.sh       # exit 0 = PASS (a few seconds once the provider is cached)
```

`verify.sh` checks that `versions.tf` and `variables.tf` are unchanged, then runs
`terraform fmt -check`, `init -backend=false` and `validate` on a copy, then `terraform plan`
with test values for every variable, a placeholder access token, and outbound HTTP(S) sent
to a closed port, so nothing can reach Google Cloud. A Python policy check then reads
`terraform show -json` of the plan: planned values and the references between resources.
It lists every problem it finds, not just the first. Exit `2` means the provider couldn't
be downloaded (no registry access): not your fault. Provider downloads are cached in
`work/.tf-plugin-cache` (set `TF_PLUGIN_CACHE_DIR` to use your own cache).

And you can explain, without notes, why each change you made matters in production: what
would have happened without it.

## ☁ Optional: deploy it for real (validate-only)

**☁ cloud · ☁ untested: validate only.** The graded part never touches a cloud. This
section has been checked with `init`, `validate` and an offline plan, never applied. Expect
to fix small things on the first run.

**Cost (estimate, as of 2026-12; check the Cloud Run, Pub/Sub and Artifact Registry
pricing pages):** with no traffic, the service scales to zero and costs nothing; a few
hundred test messages are well inside the free tiers; the image in Artifact Registry
costs a few cents per month. **Well under $1 for an afternoon.** Always finish with
`terraform destroy`.

1. In a sandbox project you can delete things in, enable the APIs:
   `gcloud services enable run.googleapis.com pubsub.googleapis.com iam.googleapis.com artifactregistry.googleapis.com`.
2. Build your l25 server into an image (a multi-stage Dockerfile as in
   [l16](../../l16-container-image/)) and push it to an Artifact Registry repository.
3. Apply with your values (use `gcloud auth application-default login` for credentials):

   ```bash
   cd work/infra
   terraform apply \
     -var project_id=YOUR_PROJECT \
     -var project_number="$(gcloud projects describe YOUR_PROJECT --format='value(projectNumber)')" \
     -var image=REGION-docker.pkg.dev/YOUR_PROJECT/REPO/pushsvc:TAG \
     -var downstream_url=https://YOUR_RECORDS_API
   ```

4. Publish a good message and a poison one, and watch them:

   ```bash
   gcloud pubsub topics publish orders --message='{"order_id":"o-1","kind":"payment","amount_cents":100}'
   gcloud pubsub topics publish orders --message='not json'
   gcloud logging read 'resource.type="cloud_run_revision"' --limit=20 --freshness=10m
   ```

   The poison message should reach the dead-letter holder subscription after your
   `max_delivery_attempts` (with your backoff, that takes a few minutes).
5. `terraform destroy` with the same variables, and check that nothing labelled
   `course=platform-engineering` is left (`gcloud run services list`,
   `gcloud pubsub topics list`, `gcloud pubsub subscriptions list`,
   `gcloud iam service-accounts list`).

## Rules

- No AI assistance. The tutorial, `terraform providers schema -json`, the provider docs and
  the references in the tutorial's Further reading are yours.
- Review first: in `MY-NOTES.md`, list every problem you find in the draft **before** you
  run `verify.sh`, then compare.
- Don't edit `verify.sh`, `starter/`, `versions.tf` or `variables.tf`.
