# l06 Operating a GCP organization: audit logs, sinks, assets and quotas

By the end you can say which audit log records what and whether it's on, route every
project's audit logs to one place the platform controls, read an `AuditLog` entry well enough
to answer "who changed this and why is it denied", find resources and access across the org
with Cloud Asset Inventory, and keep quotas from becoming outages.

## Why it matters on a platform team

Once the landing zone exists (l04), most platform-team days are operations: a team says
"something changed and now we get 403s", security asks who touched a key, a deploy fails on a
quota nobody knew about. The answers are in the audit logs and the asset inventory, if they
were kept and if someone can read them. Module 12 covers observability of *workloads*; this
lesson is observability of the *cloud control plane*. Billing data and cost alerts are in
module 21.

## Concepts

### Cloud Audit Logs: four kinds

Every Google Cloud service writes audit log entries, per project, folder and organization,
into four logs:

| Log | Records | On? | Typical use |
|---|---|---|---|
| **Admin Activity** (`cloudaudit.googleapis.com%2Factivity`) | calls that change configuration or metadata: create a bucket, set IAM, change a firewall | always; can't be turned off; no charge | who changed this |
| **Data Access** (`...%2Fdata_access`) | calls that read configuration or metadata (`ADMIN_READ`) and that read or write user data (`DATA_READ`, `DATA_WRITE`) | **off** for most services (BigQuery is the usual exception); turned on per service in the IAM policy's `auditConfigs`; billed as log volume | who read this; exfiltration questions |
| **System Event** (`...%2Fsystem_event`) | Google's own actions on your resources: live migration, preemption, autoscaler | always; no charge | "nobody did this", and that's true |
| **Policy Denied** (`...%2Fpolicy`) | calls refused because of a security policy, notably VPC Service Controls | on by default; can be excluded | why is it denied |

Retention depends on the bucket the log lands in: by default Admin Activity, System Event and
similar go to the `_Required` bucket (kept about 400 days, can't be changed or deleted) and
the rest to `_Default` (about 30 days, configurable). Check the current figures and quotas in
the docs; and plan on routing what you need to keep longer to a bucket you control.

Data Access logs matter most and are the ones that are usually off. Turning them on is an IAM
policy change, at the org, folder or project:

```yaml
auditConfigs:
- service: storage.googleapis.com
  auditLogConfigs:
  - logType: DATA_READ
  - logType: DATA_WRITE
    exemptedMembers:
    - serviceAccount:bulk-loader@exm-data-prd.iam.gserviceaccount.com
```

Turn them on for the services that hold sensitive data (Storage, BigQuery, Secret Manager,
KMS, Cloud SQL) in prod folders, exempt known high-volume service identities, and put a number
on the log bill before you do. A Data Access log you didn't enable before the incident can't
be enabled after it.

### Reading an audit log entry

Every entry is a `LogEntry` whose `protoPayload` is an `AuditLog`. The fields that answer
most questions:

```json
{
  "logName": "projects/exm-orders-prd/logs/cloudaudit.googleapis.com%2Factivity",
  "timestamp": "2026-12-09T14:02:13.481920Z",
  "resource": {"type": "gcs_bucket", "labels": {"project_id": "exm-orders-prd", "bucket_name": "exm-orders-prd-exports"}},
  "protoPayload": {
    "@type": "type.googleapis.com/google.cloud.audit.AuditLog",
    "serviceName": "storage.googleapis.com",
    "methodName": "storage.setIamPermissions",
    "resourceName": "projects/_/buckets/exm-orders-prd-exports",
    "authenticationInfo": {
      "principalEmail": "sa-tf-projects@exm-seed-bootstrap.iam.gserviceaccount.com",
      "serviceAccountDelegationInfo": [{"firstPartyPrincipal": {"principalEmail": "someone@example.com"}}]
    },
    "requestMetadata": {"callerIp": "10.128.0.23", "callerSuppliedUserAgent": "Terraform/1.17.2 ..."},
    "authorizationInfo": [{"permission": "storage.buckets.setIamPolicy", "granted": true}],
    "serviceData": {"policyDelta": {"bindingDeltas": [
      {"action": "REMOVE", "role": "roles/storage.objectViewer", "member": "serviceAccount:orders-api@..."}]}},
    "status": {}
  }
}
```

(Shortened and illustrative; the field names are real, and services vary in which optional
fields they fill.)

- **`authenticationInfo.principalEmail`** is the identity that made the call. When that's a
  service account someone impersonated (l01), **`serviceAccountDelegationInfo`** holds the
  chain back to the human or workload that started it. Read both: "Terraform's SA did it" is
  not an answer.
- **`serviceAccountKeyName`** appears when the call used a user-managed SA key: it's the
  fastest way to tie activity to one leaked key.
- **`requestMetadata.callerIp`**: a public address, a private one (`10.x`, a VPC or private
  pool), or `private` / `gce-internal-ip` for Google-internal paths.
- **`authorizationInfo[].granted`** and **`status.code`** separate what happened from what was
  attempted: `7` is PERMISSION_DENIED, `9` FAILED_PRECONDITION (org policy refusals carry the
  constraint in `status.details` as a `PreconditionFailure` violation), `5` NOT_FOUND.
- **IAM changes** carry a **`policyDelta`** (in `serviceData` or `metadata` depending on the
  service): the bindings added and removed. One `setIamPolicy` that removes and adds in one
  go is the signature of an authoritative IAM resource (l04).
- **VPC-SC denials** (Policy Denied log) carry `metadata` of type
  `VpcServiceControlAuditMetadata` with the `vpcServiceControlsUniqueId` the caller saw in the
  error, the `violationReason`, the perimeter, and ingress or egress violation details.

Queries in the Logging query language, in the Logs Explorer or
`gcloud logging read FILTER --project=P --freshness=2d --format=json`:

```text
protoPayload.methodName:"setIamPolicy" OR protoPayload.methodName:"SetIamPermissions"
protoPayload.serviceData.policyDelta.bindingDeltas.member="serviceAccount:orders-api@exm-orders-prd.iam.gserviceaccount.com"
protoPayload.metadata.vpcServiceControlsUniqueId="Xq7LmA2tR9vB4kZp1sYd6cWe8nHj3fGu"
protoPayload.authenticationInfo.serviceAccountKeyName:"keys/7c1e5a9b"
protoPayload.status.code=7 AND resource.type="gcs_bucket"
```

### Routing logs to one place

The **Log Router** decides where each entry goes. **Sinks** at a project, folder or
organization match entries by filter and send them to a destination: a **log bucket** (in any
project, queryable in place, with Log Analytics for SQL), BigQuery, Cloud Storage (cheap, for
long-term archive), Pub/Sub (to a SIEM), or another project's Log Router.

The platform pattern is an **aggregated sink** at the organization (`--include-children`)
sending all audit logs to a log bucket in a central logging project:

```bash
gcloud logging buckets create org-audit --location=global --retention-days=400 \
    --project=exm-logging
gcloud logging sinks create org-audit \
    logging.googleapis.com/projects/exm-logging/locations/global/buckets/org-audit \
    --organization=100000000001 --include-children \
    --log-filter='logName:"cloudaudit.googleapis.com"'
# the sink has a writer identity (a Google-managed SA); grant it Bucket Writer on the destination
gcloud logging sinks describe org-audit --organization=100000000001 --format='value(writerIdentity)'
```

- The sink's **writer identity** needs write access to the destination; nothing arrives until
  it does, and nothing errors loudly either. Check the sink's error metrics.
- An org sink **copies**; projects still keep their own copy unless you make the sink
  *intercepting* or add exclusions. Decide deliberately: double storage is a cost line.
- Readers of the central bucket see every project's logs. Use **log views** to give a team
  only its projects' entries, and keep the logging project's IAM small: it's where you go to
  find out who did something, so the people being investigated shouldn't be able to change it.
- Locking a bucket's retention makes it tamper-resistant; it also can't be undone.

### Security Command Center, briefly

**Security Command Center** (SCC) is the org-wide findings service: Security Health Analytics
(misconfigurations such as public buckets, SA keys, open firewall rules), threat detection
over logs and runtime (in the higher tiers), and findings from other services, all with a
resource, a category and a severity. It's activated at the organization, comes in tiers with
different detectors and prices, and its findings can be exported (Pub/Sub, BigQuery) and
muted by rule. For this course the important part is that it's where your guardrails (l02)
and audit logs turn into a list someone works through; check the current tiers and detectors
before promising coverage.

### Cloud Asset Inventory

**Cloud Asset Inventory** keeps the current (and, for a window, recent historical) state of
resources and IAM policies across the org, searchable without visiting each project:

```bash
# every bucket labelled env=prod in the org
gcloud asset search-all-resources --scope=organizations/100000000001 \
    --asset-types=storage.googleapis.com/Bucket --query='labels.env:prod'
# every IAM policy that mentions orders-api's SA
gcloud asset search-all-iam-policies --scope=organizations/100000000001 \
    --query='policy:orders-api@exm-orders-prd.iam.gserviceaccount.com'
# who can read this bucket, after group expansion and inheritance
gcloud asset analyze-iam-policy --organization=100000000001 \
    --full-resource-name=//storage.googleapis.com/exm-orders-prd-exports \
    --permissions=storage.objects.get
# the bucket's history over a time window
gcloud asset get-history --project=exm-orders-prd --content-type=iam-policy \
    --asset-names=//storage.googleapis.com/exm-orders-prd-exports \
    --start-time=2026-12-09T00:00:00Z
```

Exports to BigQuery give you SQL over the whole org (every SA with keys, every project
without labels, every external member). **Feeds** publish changes to Pub/Sub as they happen,
which is how "alert when anyone grants a role to `allUsers`" is built. Search syntax and
which asset types are supported change over time; check the docs.

### Quotas

Every project has **quotas**: rate quotas (API requests per minute) and allocation quotas
(CPUs per region, IP addresses, GKE clusters, SA keys). They cause failures that look like
other things: a node pool that won't scale, a Terraform apply failing halfway, a deploy timing
out. On a platform team:

- Read quotas from the Cloud Quotas API or the console's Quotas page; alert on usage through
  Cloud Monitoring's quota metrics (`serviceruntime.googleapis.com/quota/...`) before you hit
  them.
- Request increases ahead of launches and region expansions; some are automatic, some need
  review and take days. Google has added tooling that adjusts some quotas automatically;
  check what applies.
- Project-per-app-per-env (l04) spreads quota, but shared projects (the Shared VPC host, the
  CI project) concentrate it: those are the ones to watch.
- A quota error in an audit log has `status.code` 8 (RESOURCE_EXHAUSTED).

### Runbook: who changed this, and why is it denied

1. **Get the exact error**: the status message, any VPC-SC unique ID, the principal, the time.
   "It's broken" isn't a start.
2. **Denied by what?** The error usually says: a permission name (IAM), a constraint
   (org policy), a unique ID (VPC-SC), RESOURCE_EXHAUSTED (quota).
3. **IAM**: Policy Troubleshooter for the principal, permission and resource (l01). It says
   which binding is missing, or which deny rule matched.
4. **What changed?** Admin Activity logs on the resource and its ancestors around the time it
   started: filter on `resourceName` and `methodName:setIamPolicy`, read the `policyDelta`.
   `gcloud asset get-history` shows before and after.
5. **Who, really?** `principalEmail`, then `serviceAccountDelegationInfo`; then the pipeline
   run (the user agent and the CI system's logs) that applied it.
6. **VPC-SC**: search the Policy Denied log by unique ID; read the `violationReason` and the
   ingress or egress details; fix with a rule in the perimeter, reviewed, not by removing the
   service (l03).
7. **Org policy**: the constraint in `status.details`; the effective policy at the project
   (l02); an exception is a reviewed change at the narrowest node.
8. **Write down** the cause, the fix, and the guardrail or alert that would have caught it.

## Try it

From the challenge's evidence, without answering its questions:

```bash
cd challenge
python3 - <<'PY'
import collections, glob, json
es = [e for f in glob.glob("logs/*.json") for e in json.load(open(f))]
print(len(es), "entries")
print(collections.Counter(e["logName"].rsplit("%2F", 1)[1] for e in es))
print(collections.Counter(e["protoPayload"]["methodName"] for e in es).most_common(8))
PY
```

With `jq`, the same idea: `jq -r '.[].protoPayload.methodName' logs/*.json | sort | uniq -c`.
Then: how many entries have `"granted": false`, and in which projects? Which principals made
calls from an address outside `198.51.100.0/24` and `10.0.0.0/8`? Write each as a Logging
query-language filter too.

## Common mistakes

- **Data Access logs off where it matters**, discovered during the incident.
- **Stopping at `principalEmail`** when it's a service account; the delegation chain names the
  person.
- **Reading only the project's logs** when the change was made on the folder or org.
- **An org sink without the writer identity granted**, silently collecting nothing.
- **Central logs that everyone can delete or reconfigure**, including the people being
  audited.
- **Searching by time alone**; filter by resource, method and principal, then narrow by time.
- **Ignoring System Event logs** and blaming a person for a preemption.
- **Raising quotas during the outage** instead of alerting on usage before it.

## AWS ↔ GCP

| Concern | Google Cloud | AWS |
|---|---|---|
| Control-plane audit | Admin Activity audit logs (always on) | CloudTrail management events |
| Data-plane audit | Data Access audit logs (opt-in per service) | CloudTrail data events (opt-in per resource type) |
| Denied by perimeter | Policy Denied logs (VPC-SC) | CloudTrail errors; VPC endpoint policy denials |
| Org-wide collection | aggregated sink at the org to a central project | organization trail to a log-archive account |
| Query in place | log buckets + Log Analytics (SQL) | CloudTrail Lake, Athena over S3 |
| Findings | Security Command Center | Security Hub, GuardDuty, Config rules |
| Inventory and history | Cloud Asset Inventory (search, analyze IAM, history, feeds) | AWS Config (inventory, history, rules), Resource Explorer, IAM Access Analyzer |
| Quotas | per-project quotas, Cloud Quotas API | Service Quotas, per account and region |

## Check yourself

1. A bucket's IAM changed on Tuesday. Which audit log has the entry, and could it be missing?
2. Security asks who downloaded objects from a prod bucket last week. What has to have been
   true before last week for you to answer?
3. An entry's `principalEmail` is a Terraform service account. How do you find the person?
4. A team reports `vpcServiceControlsUniqueIdentifier: ...` in an error. Where do you look and
   what two things in the entry tell you how to fix it?
5. You created an org sink to a central bucket and nothing arrives. What's the first thing to
   check?
6. How do you find every principal that can read secrets in the prod folder, including through
   groups?

<details>
<summary>Answers</summary>

1. Admin Activity, in the bucket's project. It's always on and can't be disabled, so it isn't
   missing (unless the change was made somewhere else: a folder or the org, in their logs).
2. Data Access logs (`DATA_READ`) for Cloud Storage had to be enabled on that project or an
   ancestor, and retained long enough. Without them there's no record of reads.
3. `authenticationInfo.serviceAccountDelegationInfo` lists who impersonated the SA; then the
   CI run (user agent, time) that applied the change.
4. The Policy Denied log, filtered on `protoPayload.metadata.vpcServiceControlsUniqueId`. The
   `violationReason` and whether it's an ingress or egress violation (with the perimeter and
   target resource) say which rule, in which perimeter, would allow it.
5. The sink's writer identity has permission to write to the destination (Bucket Writer on the
   log bucket's project, or the destination's equivalent), and the filter matches.
6. `gcloud asset analyze-iam-policy` with the folder as scope and
   `secretmanager.versions.access` as the permission; it expands groups and inheritance. (Or
   Policy Analyzer in the console, which is the same thing.)

</details>

## The challenge

[challenge/](challenge/): a day of synthetic audit logs from four projects and an on-call
ticket with four problems: 403s nobody admits to, a VPC-SC denial with a unique ID, a refused
key creation, and reads from outside the corporate ranges. Find who, what, when and how much,
with the misleading entries left in. Answers go in a JSON file; `verify.sh` names the wrong
ones.

## Optional: on a real project ☁

Not graded. Needs a project you own (an organization for the sink step). Cost: Admin Activity
logs are free; Data Access logs and log storage past the free allotment are billed by volume
(small for a test; check current pricing).

1. Make an IAM change on a test bucket with `gcloud storage buckets add-iam-policy-binding`,
   then find it: `gcloud logging read 'protoPayload.methodName:"SetIamPermissions"' --freshness=1h --format=json`.
   Find the `policyDelta`.
2. Turn on `DATA_READ` for Cloud Storage on the project, read an object, and find the entry.
3. With an organization: create a log bucket and an org sink with `--include-children` as
   above, grant the writer identity, and watch entries arrive.
4. Run `gcloud asset search-all-iam-policies` for your own user across your scope.
5. Teardown: delete the sink first, then the log bucket (it lingers in a deleted state for a
   few days), turn the Data Access config back off, delete the test bucket.

## Further reading

- *Official Google Cloud Certified Professional Cloud Security Engineer Exam Guide*, 2nd ed.
  (Chowdhary, Kulkarni): ch 12 (Cloud Logging: audit log types, sinks and aggregated export,
  log buckets and retention), ch 14 (Security Command Center), ch 8 (VPC Service Controls).
- *Google Cloud for DevOps Engineers* (Madamanchi): ch 10 (Cloud Operations: Logging and
  Monitoring from the operator's side).
- *Google Cloud Cookbook* (Costa, Hodun): ch 11 (security and access recipes).
- Cloud Audit Logs: <https://cloud.google.com/logging/docs/audit>, the `AuditLog` type:
  <https://cloud.google.com/logging/docs/reference/audit/auditlog/rest/Shared.Types/AuditLog>
- Aggregated sinks: <https://cloud.google.com/logging/docs/export/aggregated_sinks>, log
  query language: <https://cloud.google.com/logging/docs/view/logging-query-language>
- VPC Service Controls audit logs and troubleshooting:
  <https://cloud.google.com/vpc-service-controls/docs/troubleshooting>
- Cloud Asset Inventory: <https://cloud.google.com/asset-inventory/docs/overview>
- Security Command Center: <https://cloud.google.com/security-command-center/docs/security-command-center-overview>
- Quotas: <https://cloud.google.com/docs/quotas/overview>
