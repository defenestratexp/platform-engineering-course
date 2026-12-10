# l01 Resource hierarchy and IAM in depth

By the end you can read any Google Cloud allow policy and say exactly who can do what and
why, design grants that are least privilege by construction, use conditions, deny policies
and service-account impersonation on purpose, and debug "why is this allowed?" and "why is
this denied?" the way Policy Troubleshooter does.

## Why it matters on a platform team

On a GCP platform the IAM design *is* the security design. Every project the platform vends
inherits from folders you own, every pipeline runs as a service account you created, and every
incident review eventually asks "who could have done this?". [f09](../../00-fundamentals/f09-cloud-identity/)
gave you the vocabulary. This lesson is the mechanism: how a decision is computed, where it
goes wrong, and how platform teams structure grants so that they stay right as the org grows.

## Concepts

### The hierarchy is the policy tree

An **organization** resource exists because a Cloud Identity or Google Workspace account
exists: the org is created from that directory, and its numeric ID (`organizations/123...`)
never changes. People and groups live in the directory, not in the org. The org holds
**folders** (nestable, with a depth limit; it has been ten levels, check the current quotas
page) and **projects**. Resources such as buckets, clusters, secrets and service accounts
live in exactly one project.

A project has two identifiers: the **project ID** you chose (`shop-prod`, globally unique,
immutable) and the **project number** Google assigned (`300000000021`). APIs, logs and some
service-agent emails use the number. You will need both, and mixing them up is a classic
"member doesn't exist" error.

Three things flow down the tree:

1. **IAM allow policies**: inherited and additive (this lesson).
2. **IAM deny policies**: attached to the org, a folder or a project; apply below.
3. **Organization policies**: configuration constraints, not permissions (l02).

```bash
# the path from a project to the org: the order IAM walks
gcloud projects get-ancestors shop-prod
```

Moving a project between folders keeps the bindings on the project itself and swaps every
inherited one. Treat a move as a security change and review the destination first.

### Anatomy of an allow policy

An **allow policy** is a document attached to one resource:

```json
{
  "version": 3,
  "etag": "BwYx9k2Lq0E=",
  "bindings": [
    {
      "role": "roles/container.developer",
      "members": ["group:shop-oncall@example.com"],
      "condition": {
        "title": "break-glass-until-2026-12-31",
        "expression": "request.time < timestamp(\"2026-12-31T00:00:00Z\")"
      }
    }
  ]
}
```

- **bindings**: a role, the **members** (principals) granted it, and an optional condition.
- **etag**: optimistic concurrency. `setIamPolicy` is read-modify-write; if someone changed
  the policy since you read it, your write fails instead of silently erasing their change.
  This is why `add-iam-policy-binding` (which reads, edits and writes for you) is safer than
  hand-editing JSON in a script.
- **version**: must be `3` when any binding has a condition. Writing a conditional binding
  with version 1 is rejected, and reading a policy with version 1 hides the conditions, which
  is how old tooling strips them by accident.

Members take a prefix: `user:`, `group:`, `serviceAccount:`, `domain:`, plus the two public
specials `allUsers` (anyone, anonymous included) and `allAuthenticatedUsers` (anyone with
*any* Google account, which is not "anyone in our company"). Federated identities from
workload identity pools use `principal://` and `principalSet://` identifiers.

### How a decision is computed

When a principal calls an API, the service asks IAM: does this principal have permission
`P` on resource `R`? IAM answers in this order:

1. **Expand the principal.** The caller, every group it belongs to (nested groups count),
   its domain, and the public specials.
2. **Deny policies first.** Walk `R`'s ancestors. If any deny rule on the project, a folder
   or the org names one of those identities, lists `P`, doesn't except the caller, and its
   `denialCondition` (if any) is true, the answer is **deny**. Nothing can override it.
3. **Allow policies.** Collect the bindings on `R` and on every ancestor. If any binding's role
   contains `P`, its members include one of the caller's identities, and its condition (if
   any) is true, the answer is **allow**.
4. Otherwise **deny**: GCP is default-deny.

(Newer controls such as principal access boundary policies add another check that limits
which resources a principal is *eligible* to access; check the current IAM docs if your org
uses them.)

Two consequences drive every design decision below:

- **Allow is a union.** A lower level can never take away what a higher level grants. If
  `roles/editor` is bound on a folder, no project policy below it can remove that. The only
  subtraction is a deny policy.
- **Every binding is independent.** An unconditional binding and a conditional binding for
  the same principal and role don't interact; the unconditional one wins by simply matching.
  When a time-boxed grant "didn't expire", look for a second, unconditional path.

### Roles: pick the smallest that works

f09 covered the three kinds. The practical rules:

- **Basic roles** (`owner`, `editor`, `viewer`) span every service and keep growing as Google
  adds services. `editor` includes data access to most services (object reads, secret
  payloads) and `iam.serviceAccounts.actAs`, which lets the holder run code as any service
  account in scope. Ban them outside sandboxes.
- **Predefined roles** are maintained by Google and track new permissions. Prefer them.
- **Custom roles** trim a predefined role. They live at the org (usable anywhere in it) or in
  one project (usable only there), can't contain some permissions (`TESTING` or
  `NOT_SUPPORTED` launch stages), and don't pick up new permissions when a service adds them.
  Someone has to own their upkeep.

Find the permissions a task needs, find the roles that contain them, bind the smallest role at
the lowest node that works:

```bash
gcloud iam roles describe roles/storage.objectViewer --format='value(includedPermissions)'
gcloud iam roles create keyRotator --organization=123456789012 \
    --title="Key rotator" --permissions=iam.serviceAccountKeys.list,iam.serviceAccountKeys.delete
```

Watch the split between *configuration* and *data* permissions: `storage.buckets.get` vs
`storage.objects.get`, `secretmanager.secrets.get` vs `secretmanager.versions.access`,
`logging.logEntries.list` vs `logging.privateLogEntries.list` (Data Access audit logs). An
auditor needs the first of each pair, almost never the second.

### Service accounts: identities that are also resources

A **service account** (SA) is a principal workloads run as. It is also a **resource** with
its own allow policy, which says who may *use* it. There are three distinct ways to use one:

| You want to | Permission | Typical role, granted **on the SA** |
|---|---|---|
| attach the SA to a VM, Cloud Run service, Cloud Build trigger, node pool | `iam.serviceAccounts.actAs` | `roles/iam.serviceAccountUser` |
| mint tokens for it from your own credentials (impersonation) | `iam.serviceAccounts.getAccessToken`, `signJwt`, ... | `roles/iam.serviceAccountTokenCreator` |
| let a Kubernetes service account or external identity become it | `getAccessToken` via the workload pool | `roles/iam.workloadIdentityUser` |

**Grant these on the individual SA, never on the project or folder.** A project-level
`serviceAccountTokenCreator` lets the holder become *every* SA in the project, including the
one with `roles/owner`. That is the most common privilege-escalation path in GCP reviews.

**Impersonation** is how humans and pipelines should get elevated access: you keep your own
identity, ask IAM Credentials for a short-lived token for the SA, and the audit log records
both you and the SA (`serviceAccountDelegationInfo`, l06).

```bash
# one command as the deployer
gcloud container clusters list --project=shop-prod \
    --impersonate-service-account=deployer-prod@shop-prod.iam.gserviceaccount.com
# or every command in this configuration
gcloud config set auth/impersonate_service_account deployer-prod@shop-prod.iam.gserviceaccount.com
```

Terraform's Google provider takes the same idea (`impersonate_service_account` in the provider
block), which is how a pipeline that authenticates as itself plans as a stage-specific SA (l04).

**Keys** are the opposite: a long-lived private key that works from anywhere until someone
deletes it. Avoid them. Attached SAs, Workload Identity (09 l02) and Workload Identity
Federation cover nearly every case; the org policy `iam.disableServiceAccountKeyCreation`
(l02) and a deny policy on `iam.googleapis.com/serviceAccountKeys.create` make "no keys" stick.

**Default and service-agent accounts.** Enabling Compute Engine creates a default compute SA,
which in older orgs was automatically granted `roles/editor` on the project. Newer orgs get
an org policy that stops that grant; check what yours has. **Service agents**
(`service-PROJECT_NUMBER@gcp-sa-....iam.gserviceaccount.com`) are Google-managed SAs that a
service uses to act in your project. Don't remove their grants and don't let anyone
impersonate them.

### IAM Conditions

A **condition** is a CEL expression on request and resource attributes. The binding applies
only while it is true. The common shapes:

```text
request.time < timestamp("2026-12-31T00:00:00Z")                       # expiring grant
resource.name.startsWith("projects/_/buckets/shop-prod-exports")        # one bucket from a project grant
resource.type == "secretmanager.googleapis.com/Secret" &&
  resource.name.endsWith("/secrets/stripe-key")                         # one secret
resource.matchTag("123456789012/env", "prod")                          # tag-based access
```

What to know before you rely on one:

- Not every service and resource type evaluates `resource.*` attributes; the IAM Conditions
  docs list which do. Where they aren't supported, the condition can evaluate in ways you
  didn't intend. Test with Policy Troubleshooter.
- Some roles and members can't appear in conditional bindings (`allUsers` and
  `allAuthenticatedUsers` among them; the limitations page has the current list), and an
  expression has a limit on logical operators (12 at the time of writing).
- **Tags** (org-defined key/values, not labels and not network tags) are inherited down the
  hierarchy, so `resource.matchTag` gives you attribute-based access: "SREs get
  `container.developer` wherever `env=prod`", without one binding per project.

```bash
gcloud projects add-iam-policy-binding shop-prod \
    --member=group:shop-oncall@example.com --role=roles/container.developer \
    --condition='expression=request.time < timestamp("2026-12-31T00:00:00Z"),title=break-glass-dec'
```

### Deny policies

A **deny policy** caps permissions regardless of any allow. It attaches to an org, folder or
project, and each rule names denied principals, denied permissions, optional exceptions and an
optional `denialCondition`. Two format differences trip everyone up:

- permissions are written `SERVICE.googleapis.com/RESOURCE.VERB`:
  `iam.googleapis.com/serviceAccountKeys.create`, not `iam.serviceAccountKeys.create`;
- principals use the IAM v2 identifiers: `principal://goog/subject/alice@example.com`,
  `principalSet://goog/group/sre@example.com`,
  `principal://iam.googleapis.com/projects/-/serviceAccounts/SA_EMAIL`, and
  `principalSet://goog/public:all` for everyone.

```json
{
  "displayName": "Only org admins create SA keys",
  "rules": [{
    "denyRule": {
      "deniedPrincipals": ["principalSet://goog/public:all"],
      "exceptionPrincipals": ["principalSet://goog/group/org-admins@example.com"],
      "deniedPermissions": ["iam.googleapis.com/serviceAccountKeys.create"]
    }
  }]
}
```

```bash
gcloud iam policies create deny-sa-keys \
    --attachment-point=cloudresourcemanager.googleapis.com%2Forganizations%2F123456789012 \
    --kind=denypolicies --policy-file=deny-sa-keys.json
```

Not every permission can be denied; the docs keep a list of the supported ones. Use deny
policies for a few organization-wide "never" rules, not as a second way to write allow
policies.

### Debugging: Troubleshooter, Analyzer, Recommender

- **Policy Troubleshooter**: "why can (or can't) this principal do P on R?" It walks the
  ancestry, shows each relevant binding and deny rule, and whether conditions matched.
  `gcloud policy-troubleshoot iam` takes the full resource name, the principal and the permission.
- **Policy Analyzer** (Cloud Asset Inventory): "who can do P on R?" or "what can this
  principal reach?", across the org. `gcloud asset analyze-iam-policy` answers it.
- **IAM Recommender**: compares granted permissions with what was used over a window (90
  days) and proposes smaller roles. Good input for a cleanup, not an automatic fix.

The read order for a denial is always the same: the error names the permission and the
resource. Check deny policies on the ancestry, then whether the principal you *think* is
calling is the one that is (impersonation, attached SA, node SA), then the bindings.

### IAM in Terraform: authoritative vs additive

The Google provider has three styles per resource type, and mixing them on one resource
makes two configurations fight on every apply:

| Resource | Owns | Use for |
|---|---|---|
| `google_project_iam_policy` | the whole policy | almost never: it removes everything it doesn't list, service agents included |
| `google_project_iam_binding` | every member of one role | roles one stack owns completely |
| `google_project_iam_member` | one member in one role | the default; composes safely across stacks |

The same trio exists for folders, orgs, buckets, secrets and service accounts.

## Try it

The challenge ships a small IAM model, `tools/iamsim.py`, that implements the decision order
above (inheritance, nested groups, conditions, deny-before-allow). Use it now with the
exported (broken) policies:

```bash
cd challenge && ./setup.sh
python3 tools/iamsim.py --policies starter/policies.json validate
```

It refuses the file, the way `setIamPolicy` would. Read the message, then make a scratch
copy with the one-word fix so you can explore (leave `work/` for the challenge):

```bash
python3 -c 'import json; p = json.load(open("starter/policies.json")); p["allow"]["projects/shop-prod"]["version"] = 3; json.dump(p, open("/tmp/l01-explore.json", "w"))'
alias sim='python3 tools/iamsim.py --policies /tmp/l01-explore.json'

# Why can the CI service account become the database admin?
sim check serviceAccount:ci-builder@platform-ci.iam.gserviceaccount.com \
    iam.serviceAccounts.getAccessToken \
    projects/shop-prod/serviceAccounts/db-admin@shop-prod.iam.gserviceaccount.com

# Who can read the exports bucket's objects? (expect: everyone in the model)
sim who-can storage.objects.get projects/_/buckets/shop-prod-exports

# frank isn't in shop-oncall directly. How does he get prod deploy rights, and when do they stop?
sim check user:frank@example.com container.deployments.update \
    projects/shop-prod/locations/us-central1/clusters/shop
sim check user:frank@example.com container.deployments.update \
    projects/shop-prod/locations/us-central1/clusters/shop --at 2027-01-02T00:00:00Z
```

For each line of `check` output, say which step of the decision order produced it. Then
predict, before running it, what `sim what-can user:heidi@example.com --resource projects/_/buckets/shop-prod-orders`
prints, and why an auditor holding `roles/viewer` still can't do the auditor's job.
Delete `/tmp/l01-explore.json` when you're done.

## Common mistakes

- **Trying to remove an inherited grant with a lower-level policy.** Allow is a union. Remove
  it where it's bound, or deny it.
- **`serviceAccountUser` or `serviceAccountTokenCreator` on the project.** Every SA in the
  project, privileged ones included, becomes reachable.
- **`allAuthenticatedUsers` read as "our staff".** It's every Google account on the internet.
- **Conditions written into a version 1 policy** (`INVALID_ARGUMENT`), or silently dropped by a
  tool that reads version 1 and writes back.
- **An expiring grant with a forgotten unconditional twin.** The expiry works; the access stays.
- **`setIamPolicy` without the etag** in automation: last writer wins and someone's grant
  disappears. Use `add-iam-policy-binding` or Terraform `_member` resources.
- **Project ID where a project number belongs** (service-agent emails, `principal://`
  identifiers) and the reverse.
- **Testing right after a grant.** IAM changes usually apply within a minute or two but can take
  longer; a 403 in the first minutes is not proof the grant is wrong.
- **Deny permission in the allow format** (`iam.serviceAccountKeys.create`): rejected, or in
  some tools silently never matching.

## AWS ↔ GCP

| Concern | Google Cloud | AWS |
|---|---|---|
| Hierarchy | org → folders → projects; allow policies inherited | Organization → OUs → accounts; identity policies don't inherit, SCPs and RCPs do |
| Where grants live | allow policy on the resource or any ancestor | identity policies on users/roles, plus resource policies |
| Evaluation | deny policies, then union of allows; default deny | explicit deny, then SCP/RCP/boundary/session caps, then any allow; default deny |
| Permission ceiling | IAM deny policies, principal access boundaries | SCPs, RCPs, permission boundaries, session policies |
| Workload identity | service account (attached, impersonated, federated) | IAM role (instance profile, assumed, IRSA/Pod Identity) |
| Elevating a human | impersonate an SA (`getAccessToken`) | `sts:AssumeRole` |
| Who may elevate | `serviceAccountTokenCreator` **on the SA** | the role's trust policy plus the caller's `sts:AssumeRole` permission |
| Conditions | CEL on `request.time`, `resource.name`, tags | `Condition` blocks on global and service keys |
| "Why denied?" | Policy Troubleshooter | IAM policy simulator, `Decoded` authorization messages |
| "Who can?" | Policy Analyzer | IAM Access Analyzer |

## Check yourself

1. `roles/editor` is bound to `group:devs` on the `nonprod` folder. A project in that folder
   binds `roles/viewer` to the same group. What can devs do in the project, and how would you
   actually reduce it?
2. A CI SA has `roles/iam.serviceAccountTokenCreator` on project `shop-prod`. Name the
   escalation and the fix.
3. An on-call grant with an expiry condition is still working the day after it expired. Give
   two likely causes.
4. Why does a security auditor need `roles/iam.securityReviewer` rather than `roles/viewer`?
   What does each give that the other doesn't?
5. A deny policy denies `iam.googleapis.com/serviceAccountKeys.create` to
   `principalSet://goog/public:all` at the org, with `org-admins` excepted. A project owner in
   that org tries to create a key. What happens, and does granting them
   `roles/iam.serviceAccountKeyAdmin` change it?
6. When should a platform's Terraform use `google_project_iam_binding` instead of
   `google_project_iam_member`?

<details>
<summary>Answers</summary>

1. Everything `editor` allows, in every project of the folder: allow policies are a union, and
   the project-level viewer binding adds nothing and removes nothing. Remove the folder
   binding and grant smaller roles where they're needed (or, for a hard "never", a deny
   policy).
2. It can mint tokens for *every* SA in the project, including the most privileged one, and
   act as it. Remove the project binding; grant the role on the one deployer SA it needs.
3. A second, unconditional binding for the same role (directly or through another group the
   user is in), or the grant is inherited from a folder or org binding the condition never
   covered. Policy Troubleshooter shows every path.
4. `viewer` shows configuration (and, being basic, more than an audit needs) but not IAM
   policies of resources such as buckets and secrets. `securityReviewer` reads allow policies
   across the hierarchy without data access. For logs, add `logging.viewer` (or
   `privateLogViewer` if they must read Data Access logs).
5. Denied: deny policies are evaluated before allow policies, and no allow grant can override
   them. Granting `serviceAccountKeyAdmin` adds `create` on the allow side only, so it changes
   nothing for `create` (they gain the other key permissions).
6. When that stack owns every member of that role on that resource, and you want drift removed
   (someone added a member by hand). `_member` is the default because several stacks can each
   add their own members without fighting.

</details>

## The challenge

[challenge/](challenge/): an exported set of example.com's IAM policies breaks the platform's
access spec in a dozen ways: basic roles, a public bucket, impersonation that reaches the
database admin, a break-glass grant the API rejects, no guardrail on SA keys. Fix the policies
until 50 access checks and the house rules pass in the IAM model, and the key guardrail
survives a later careless grant.

## Optional: on a real project ☁

Not graded. Needs a project you own in an organization (deny policies and folders need an
org), `gcloud`, and `roles/iam.denyAdmin` for the deny step. Cost: nothing; IAM is free.

1. Create two service accounts, `ci` and `deployer`, and grant your user
   `roles/iam.serviceAccountTokenCreator` on `ci` only.
2. Grant `ci` the Token Creator role on `deployer` (on the SA, with
   `gcloud iam service-accounts add-iam-policy-binding`), then run
   `gcloud auth print-access-token --impersonate-service-account=deployer@...`. It fails:
   impersonation doesn't chain by itself. Read the error, then look up delegation chains
   (`--impersonate-service-account=ci@...,deployer@...`) in the gcloud reference.
3. Run `gcloud policy-troubleshoot iam` for your user and `iam.serviceAccounts.getAccessToken`
   on `deployer` and read each section of the answer.
4. Teardown: `gcloud iam service-accounts delete` both SAs and remove the bindings you added.

## Further reading

- *Official Google Cloud Certified Professional Cloud Security Engineer Exam Guide*, 2nd ed.
  (Chowdhary, Kulkarni): ch 4 (resource hierarchy, inheritance, project and folder design),
  ch 5 (Cloud Identity, the directory behind the org), ch 6 (roles, service accounts and
  impersonation, conditions, Policy Intelligence).
- *Google Cloud Cookbook* (Costa, Hodun): ch 11 (custom roles from a denial message, service
  account practice, Asset Inventory).
- IAM overview and policy evaluation: <https://cloud.google.com/iam/docs/overview>,
  <https://cloud.google.com/iam/docs/policy-evaluation>
- IAM Conditions: <https://cloud.google.com/iam/docs/conditions-overview>
- Deny policies: <https://cloud.google.com/iam/docs/deny-overview>
- Service account impersonation: <https://cloud.google.com/iam/docs/service-account-impersonation>
- Policy Troubleshooter: <https://cloud.google.com/policy-intelligence/docs/troubleshoot-access>
- Terraform IAM resources: <https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/google_project_iam>
