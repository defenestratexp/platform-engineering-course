# l26 Serverless infrastructure as code, and running it

By the end you can declare a Pub/Sub-to-Cloud-Run pipeline in Terraform with the
identities it really needs (a runtime account, a push identity, the Pub/Sub service agent),
authenticated push instead of a public service, a dead-letter path that actually works,
subscription settings that match the service's timeout, and bounded scale; review someone
else's version of it; check a plan against policy without cloud credentials; and operate it:
the metrics to alert on, replaying dead letters, and rolling out a new revision.

This lesson follows [l25](../l25-serverless-with-go/): l25 wrote the handler, this one
deploys and runs it. It leans on [08 Terraform](../../08-terraform/) (the plan as a
reviewable artifact in [l03](../../08-terraform/l03-the-plan/), quality gates in
[l05](../../08-terraform/l05-quality-gates/)) rather than re-teaching Terraform.

## Why it matters on a platform team

A serverless application is a handful of small resources wired together by identities and
permissions. Each wire is a place to get it wrong quietly: a service made public because
Pub/Sub "couldn't call it", a dead-letter topic nobody can publish to, a subscription that
redelivers every message still being processed, a function running as a project editor.
None of these fail a deploy. Platform teams catch them in review and in policy checks on
the plan, and they publish the module that makes the right wiring the easy default.

## Concepts

### The pieces and how they connect

```
publisher --> [topic: orders] --> [push subscription: orders-push] --HTTPS + OIDC token--> [Cloud Run: pushsvc]
                                        |  after N failed deliveries                           runs as: pushsvc-run SA
                                        v
                                  [topic: orders-dlq] --> [pull subscription: orders-dlq-hold] --> humans, repair jobs
```

| Resource | Terraform type | Notes |
|---|---|---|
| Runtime identity | `google_service_account` | what the service's code runs as; gets only what the code calls |
| Push identity | `google_service_account` | what Pub/Sub signs push requests as; gets only `roles/run.invoker` on the one service |
| Service | `google_cloud_run_v2_service` | image, runtime SA, scaling, timeout, concurrency |
| Invoker grant | `google_cloud_run_v2_service_iam_member` | push identity may invoke this service |
| Topics | `google_pubsub_topic` | the main topic and the dead-letter topic |
| Push subscription | `google_pubsub_subscription` with `push_config` | endpoint, OIDC token, ack deadline, retry, dead-letter policy |
| Dead-letter holder | `google_pubsub_subscription` (pull) | without it, dead letters are dropped |
| Service agent grants | `google_pubsub_topic_iam_member`, `google_pubsub_subscription_iam_member` | lets Pub/Sub itself move messages to the dead-letter topic |

### Three identities, not one

- The **runtime service account** is who the code is. Every Cloud Run service should have
  its own. Left unset, the service runs as the project's **default compute service
  account**, which in many projects still holds the basic Editor role on the whole project:
  any vulnerability in the service is then a project-wide compromise. The handler in l25
  calls nothing in Google Cloud, so its account needs no roles at all. (Writing logs to
  stdout needs none either; the platform collects them.)
- The **push identity** is who Pub/Sub claims to be when it calls you. With
  `push_config.oidc_token` set, every push request carries a Google-signed OIDC token for
  that service account, and Cloud Run checks it against IAM before the request reaches your
  container: only principals with `roles/run.invoker` on that service get through. Grant
  the role **on the service** (`google_cloud_run_v2_service_iam_member`), not on the project
  (which would let that identity invoke every service in it). Keep it a separate account
  from the runtime one: the thing that may *call* the service and the thing the service
  *is* are different trust decisions.
- The **Pub/Sub service agent**,
  `service-PROJECT_NUMBER@gcp-sa-pubsub.iam.gserviceaccount.com`, is a Google-managed
  account that Pub/Sub uses to act inside your project. Dead-lettering is Pub/Sub
  publishing to your dead-letter topic and acknowledging the original delivery, so the
  agent needs `roles/pubsub.publisher` on the dead-letter topic and `roles/pubsub.subscriber`
  on the source subscription. Without them, nothing fails loudly: messages simply stay in
  the source subscription and keep being retried. Its address uses the project **number**,
  not the ID, so pass the number in as a variable (looking it up with `data
  "google_project"` works, but makes the plan depend on API access). In older projects the
  agent also needed `roles/iam.serviceAccountTokenCreator` to mint the push OIDC tokens; check
  the current push authentication docs if you're wiring an older project.

Two habits that keep IAM reviewable:

- Use `*_iam_member` resources (**additive**: "add this member to this role"). The
  `*_iam_binding` and `*_iam_policy` resources are **authoritative**: they set the complete
  member list (or policy) and remove anything else, including grants made by other teams or
  by Google for its own service agents.
- Never `allUsers` or `allAuthenticatedUsers` on a service that isn't meant to be public,
  and no basic roles (`roles/owner`, `roles/editor`, `roles/viewer`): they're far broader
  than anything one service needs.

### Making the settings agree with each other

Most production problems in this pipeline come from settings that are each reasonable and
disagree with each other:

- **Ack deadline vs request timeout.** For a push subscription the ack deadline (10-600 s)
  is how long Pub/Sub waits for your response. If the service's request timeout is 60 s
  and the ack deadline is the default 10 s, a request that takes 15 s is still running when
  Pub/Sub gives up and redelivers it: duplicates under exactly the load that makes requests
  slow. Make the ack deadline at least the request timeout.
- **Retry policy.** Without one, Pub/Sub redelivers immediately (subject to its own push
  flow control). An exponential retry policy (`minimum_backoff` / `maximum_backoff`, 0-600 s)
  spaces retries out so a struggling downstream gets room.
- **Dead-letter policy.** `max_delivery_attempts` (5-100) bounds the retries for a poison
  message. Low values dead-letter messages that only hit a brief outage; high values keep
  retrying poison for longer. 5 to 10 with a backoff retry policy covers outages of
  minutes. The dead-letter topic needs a subscription with enough retention (7 days) for
  someone to look; a topic with no subscription drops what is published to it.
- **Expiration policy.** A subscription with no activity for 31 days is deleted by default
  (`expiration_policy.ttl`). For a quiet but important pipeline (a dead-letter holder is the
  classic case), set `ttl = ""`: never expire.
- **Scaling.** `max_instance_count` caps how far a burst can scale you, and so caps the load
  on whatever you call: size it from the downstream's capacity (connections, rate limits),
  not from hope. `min_instance_count = 0` scales to zero; above 0 you pay for idle instances
  in exchange for no cold starts. `max_instance_request_concurrency` is the per-instance
  concurrency from l25.
- **Deletion protection.** Since version 6 of the Google provider,
  `google_cloud_run_v2_service` has `deletion_protection` defaulting to `true`: `terraform
  destroy` refuses to delete it. Right for production; for a lab or a preview environment,
  set it to `false` on purpose.

### Who owns the image field?

Cloud Run creates an immutable **revision** for every change to the service's template
(image, env, scaling). Two common ways to deploy:

- **Terraform owns it**: CI builds and pushes the image, then runs `terraform apply` with the
  new image passed as a variable, ideally by digest (`...@sha256:...`) rather than a tag,
  so the plan shows exactly what changes and a tag moved later can't change what runs.
- **The deploy tool owns it**: Terraform creates the service once, and CI deploys with
  `gcloud run deploy` (or Cloud Deploy). Then the Terraform resource needs `lifecycle {
  ignore_changes = [template[0].containers[0].image] }` (and the client fields), or every
  `apply` rolls the image back.

Pick one owner per field. Two owners means each overwrites the other, and the "drift" seen
in every plan is real.

### Rolling out a revision

Cloud Run's traffic settings send percentages of requests to named revisions, and **tags**
give a revision its own URL without any traffic:

```bash
# deploy without moving traffic, reachable at https://candidate---pushsvc-....run.app
gcloud run deploy pushsvc --image "$IMAGE" --no-traffic --tag candidate --region europe-west1
# send 10% to it, watch the error rate and latency, then 100%
gcloud run services update-traffic pushsvc --to-tags candidate=10 --region europe-west1
gcloud run services update-traffic pushsvc --to-latest --region europe-west1
# roll back: everything to the previous revision
gcloud run services update-traffic pushsvc --to-revisions pushsvc-00041-xyz=100 --region europe-west1
```

For a Pub/Sub push service, "traffic" means messages: a bad revision at 10% fails 10% of
deliveries, which Pub/Sub retries, possibly onto the good revision. That makes canaries
gentle, and also hides failures from a dashboard that only looks at final outcomes; watch
the revision's own error rate. Lambda's equivalent is versions (immutable snapshots) and
aliases (movable pointers) with weighted routing between two versions.

### Running it: what to watch

| Signal | Where | Alert when |
|---|---|---|
| Oldest unacknowledged message age | Pub/Sub subscription metric `oldest_unacked_message_age` | above a few minutes: the pipeline is falling behind or failing |
| Undelivered messages | `num_undelivered_messages` | growing for a sustained period |
| Dead-lettered messages | the dead-letter holder subscription's `num_undelivered_messages` | above 0: someone has to look |
| Push request outcomes | `push_request_count` by `response_class` | a rise in errors |
| Request latency, 5xx rate, instance count | Cloud Run service metrics | latency near the timeout; instances pinned at max (you're capped) |
| Container start-up latency | Cloud Run `container/startup_latencies` | cold starts getting slower (l25) |

The age of the oldest unacknowledged message is the one to page on: it captures "nothing
is being processed" whatever the cause.

**Dead letters need a procedure**, written before the first one arrives: inspect them
(`gcloud pubsub subscriptions pull orders-dlq-hold --limit=10` shows messages without
acknowledging them), fix the cause (a bug fix, a data repair), then republish the fixed
messages to the main topic, or discard them deliberately, and acknowledge them on the
holder. A dead-letter topic nobody reads is a slower way of losing messages.

### Checking a plan without the cloud

`terraform plan` normally needs credentials, because the provider refreshes existing
resources and evaluates data sources against the API. For a configuration that only
creates resources and has no data sources, the plan can be computed from the configuration
alone: that is how this lesson's `verify.sh` works. It gives the provider a placeholder
access token in an override file, points outbound HTTP(S) at a closed port so nothing
reaches Google even by accident, plans with fixed test values for every variable, and
reads `terraform show -json` of the plan. The JSON has two useful parts:

- `planned_values`: every resource's attributes as they will be created (an attribute only
  known after apply shows as missing; the service account's email, for instance, is known
  at plan time because it is derived from the account ID and project);
- `configuration`: the expressions, including which other resources each one
  **references** (`"references": ["google_pubsub_topic.orders_dlq.id", ...]`), so a check
  can confirm that the dead-letter topic *is* the other topic, not just a string that looks
  like it.

The same idea runs in CI against real plans with policy engines (Open Policy Agent with
conftest, Sentinel, or a short script like this lab's): the policy reads the plan, not the
HCL, so it judges what will exist, however the code is written.

## Try it

From the challenge (run `./setup.sh` first):

```bash
cd work/infra
terraform init -backend=false     # downloads the google provider (once)
terraform validate                # the draft is valid HCL: validity isn't the question
grep -n 'member\|role\|project' main.tf
```

Before reading the challenge, review the draft as if it were a pull request: list every
problem you can find, and for each one, what would happen in production. Then run
`../../verify.sh` and compare its list with yours.

## Common mistakes

- **`allUsers` as invoker** to "fix" Pub/Sub getting 403. The fix is an OIDC token on the
  push subscription and `roles/run.invoker` for that identity.
- **No runtime service account**: the service runs as the default compute account, often a
  project Editor.
- **Authoritative IAM** (`_iam_binding`, `_iam_policy`) in a shared project: grants made by
  others disappear on the next apply.
- **A dead-letter topic without the service agent's grants**, or without a subscription.
- **Ack deadline shorter than the request timeout**: duplicates exactly when you're slow.
- **Hard-coded project IDs** in one or two resources: the staging plan quietly changes
  production.
- **`deletion_protection` left at its default** in an environment you expect to tear down.
- **Two owners for the image** (Terraform and `gcloud run deploy`): every apply rolls back
  the last deploy.
- **Data sources in a module that must plan offline**, or in a CI policy step that has no
  credentials.

## AWS ↔ GCP

| GCP (this lesson) | AWS |
|---|---|
| `google_cloud_run_v2_service` | `aws_lambda_function` (+ `aws_lambda_alias` for rollouts) |
| runtime service account | Lambda execution role (`aws_iam_role` + policy), one per function |
| push identity + `roles/run.invoker` on the service | `aws_lambda_permission` letting a principal (`sns.amazonaws.com`, an API Gateway) invoke the function, scoped by `source_arn` |
| `google_pubsub_subscription` (push) | `aws_lambda_event_source_mapping` from an SQS queue, or an SNS subscription |
| `dead_letter_policy` + `max_delivery_attempts` | SQS `redrive_policy` + `maxReceiveCount` |
| ack deadline | SQS visibility timeout (at least 6 times the function timeout, by AWS's guidance, for SQS event sources) |
| Pub/Sub service agent grants for dead-lettering | SQS queue policy allowing the source queue / SNS to send to the DLQ |
| `max_instance_count` | reserved concurrency; `maximum_concurrency` on the event source mapping |
| revisions, tags, traffic splits | versions, aliases, weighted alias routing |

## Check yourself

1. Pub/Sub's push requests get 403 from Cloud Run. A teammate proposes granting
   `roles/run.invoker` to `allUsers`. What do you do instead, in Terraform terms?
2. Why does the Pub/Sub service agent need any role at all, and which two?
3. The service's request timeout is 120 s and the subscription's ack deadline is 10 s. What
   do you see in production under load?
4. Why pass the project number as a variable instead of using `data "google_project"`?
5. Your CI deploys with `gcloud run deploy`, and Terraform also manages the service. What
   goes wrong, and what are the two fixes?
6. Which single metric would you page on for this pipeline, and why that one?

<details>
<summary>Answers</summary>

1. Create a push service account, grant it `roles/run.invoker` on the service with a
   `google_cloud_run_v2_service_iam_member`, and set `push_config.oidc_token` on the
   subscription to that account (optionally with the service URL as audience). Cloud Run
   then admits Pub/Sub's signed requests and nobody else's.
2. Dead-lettering is Pub/Sub acting inside your project: it publishes the message to your
   dead-letter topic and acknowledges it on your subscription. That takes
   `roles/pubsub.publisher` on the dead-letter topic and `roles/pubsub.subscriber` on the
   source subscription.
3. Requests that take longer than 10 s are redelivered while still running, so the same
   message is processed concurrently and repeatedly, and load grows exactly when the
   service is already slow. Dedup hides some of it; the ack deadline must be at least the
   request timeout.
4. A data source is read from the API at plan time, so the plan needs credentials and
   network, and can't be checked offline (in CI policy steps or reviews). The number never
   changes for a project, so a variable costs nothing.
5. Each overwrites the other: `gcloud` deploys a new image, and the next `terraform apply`
   puts the old one back (and the plan always shows drift). Either make Terraform the
   deployer (pass the image digest as a variable in CI), or make the deploy tool the owner
   and add `lifecycle { ignore_changes = [...] }` for the image in Terraform.
6. The subscription's oldest unacknowledged message age: it rises whatever the cause
   (service down, every message failing, too slow, scaled to its cap), and it measures what
   users feel, how stale the processing is.

</details>

## Further reading

- *Hands-On Serverless Applications with Go* (Mohamed Labouardy): ch 14 (infrastructure as
  code for serverless: Terraform, implicit dependencies, the invoke permission that's easy
  to forget, state), ch 6 (versions and aliases for rollouts), ch 8 (concurrency limits as
  downstream protection), ch 11 (metrics, alarms and tracing), ch 12 (least privilege, one
  role per function). The book's examples are AWS; this lesson maps them to Google Cloud.
- *Event-Driven Architecture in Golang* (Michael Stack): ch 11 (deploying event-driven
  services to the cloud with Terraform), ch 12 (monitoring and observability).
- Terraform Google provider: [google_cloud_run_v2_service](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/cloud_run_v2_service),
  [google_pubsub_subscription](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription),
  [IAM resources: member vs binding vs policy](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_topic_iam).
- Google Cloud: [authenticating push subscriptions](https://cloud.google.com/pubsub/docs/authenticate-push-subscriptions),
  [dead-letter topics](https://cloud.google.com/pubsub/docs/handling-failures),
  [Pub/Sub monitoring](https://cloud.google.com/pubsub/docs/monitoring),
  [Cloud Run rollouts and traffic](https://cloud.google.com/run/docs/rollouts-rollbacks-traffic-migration),
  [service identity](https://cloud.google.com/run/docs/securing/service-identity).
- [terraform show -json output format](https://developer.hashicorp.com/terraform/internals/json-format).
