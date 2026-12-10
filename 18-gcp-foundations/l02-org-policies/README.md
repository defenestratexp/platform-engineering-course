# l02 Organization policies and guardrails

By the end you can say what an organization policy constrains and how it differs from IAM,
compute the effective policy on any project from the policies above it (inheritance, merge,
replace, reset, booleans), write the platform guardrails most GCP orgs need, add a custom
constraint, and roll a new guardrail out with dry run before it breaks anyone.

## Why it matters on a platform team

IAM answers *who* may call an API. Organization policy answers *what may exist at all*,
whoever asks: no public IPs, no buckets outside approved regions, no service account keys, no
outside identities in IAM. These are the guardrails that let a platform hand teams
`roles/owner` on their sandbox and still sleep. They're also the source of the most confusing
"permission" errors a developer will bring you, because an owner gets refused too.

## Concepts

### Constraints, policies and the service

- A **constraint** is a rule Google (or you) defined: `constraints/gcp.resourceLocations`,
  `constraints/iam.disableServiceAccountKeyCreation`. It has a type and a default behaviour.
- An **organization policy** sets a constraint on one node: the organization, a folder or a
  project. Resources inherit from their project.
- The **Organization Policy Service** checks the effective policy whenever a supported
  service creates or changes a resource. A violation fails the API call as a precondition
  failure (`FAILED_PRECONDITION`, or HTTP 412 from Cloud Storage) with a message naming the
  constraint. The wording varies by service; this one is illustrative:

```text
ERROR: (gcloud.storage.buckets.create) HTTPError 412: 'us-west2' violates constraint
'constraints/gcp.resourceLocations' on the resource 'projects/shop-prod/buckets/shop-prod-tmp'.
```

Two properties to keep in mind:

- **It's not IAM.** No role lets you bypass a constraint by calling the API. Changing the
  *policy* needs `roles/orgpolicy.policyAdmin` on that node, which is why that role belongs
  to very few people, and almost never at project level.
- **It's not retroactive.** Policies are checked on create and update. A bucket created in a
  forbidden region last year is still there; finding it is a job for Asset Inventory or
  Security Command Center (l06).

### Two kinds of constraint

**Boolean** constraints are on or off: `enforce: true` or `false`.
`iam.disableServiceAccountKeyCreation`, `storage.uniformBucketLevelAccess`,
`compute.skipDefaultNetworkCreation`, `compute.requireOsLogin`.

**List** constraints take values to allow or deny, or `allowAll`/`denyAll`:

| Constraint | Values are | Platform use |
|---|---|---|
| `gcp.resourceLocations` | locations and value groups (`in:us-locations`, `in:europe-west1-locations`) | data residency |
| `iam.allowedPolicyMemberDomains` | Cloud Identity **customer IDs** (`C01abcd2e`), not domain names | domain-restricted sharing: no outside principals in IAM |
| `compute.vmExternalIpAccess` | full instance names, `projects/P/zones/Z/instances/NAME` | no public IPs except named edge VMs |
| `compute.restrictSharedVpcSubnetworks`, `compute.restrictVpcPeering` | subnets, networks | keep the network design intact (l03) |
| `compute.trustedImageProjects` | image projects | only golden images |

Values may carry a prefix (`is:`, `in:` for value groups, `under:` for a hierarchy subtree,
depending on the constraint). Domain-restricted sharing trips everyone once: the value is the
directory's customer ID (`gcloud organizations list` shows it), and a domain name in that list
silently matches nothing.

The policy file (v2 API, what `gcloud org-policies set-policy` takes):

```yaml
name: projects/data-eu-prod/policies/gcp.resourceLocations
spec:
  rules:
  - values:
      allowedValues:
      - in:eu-locations
```

```bash
gcloud org-policies set-policy policy.yaml
gcloud org-policies describe gcp.resourceLocations --project=data-eu-prod --effective
gcloud org-policies list --project=data-eu-prod
gcloud org-policies reset gcp.resourceLocations --project=sandbox-ana
```

(The older `gcloud resource-manager org-policies` group speaks the v1 format. New work should
use `org-policies`.)

### Computing the effective policy

Walk from the organization down to the project. At each node that has a policy:

1. **`reset: true`**: forget everything inherited; the constraint's default applies here
   (and below, unless something below sets a policy).
2. **Boolean**: the policy replaces the inherited value. The **closest** policy to the
   resource wins, so a project `enforce: false` beats an org `enforce: true`. That is why
   project-level `orgpolicy.policyAdmin` is dangerous.
3. **List, `inheritFromParent: false`** (the default): the node's values **replace** the
   inherited policy. An exception written this way can loosen or tighten in ways nobody
   intended: it throws away everything the org set.
4. **List, `inheritFromParent: true`**: the node's values **merge** with the inherited
   policy: allowed values are combined, denied values are combined, and a value denied
   anywhere in the merge stays denied.
5. **`allowAll` / `denyAll`** set the result outright at that node.

No policy anywhere means the constraint's default, which for most list constraints is "allow
all" and for most booleans "not enforced". Organizations created more recently get a set of
policies enforced at creation (secure-by-default: SA key creation off, domain-restricted
sharing, uniform bucket access and others); check what yours has before assuming a default.

A worked example. The org allows `in:us-locations`. Project `data-eu-prod` must be EU-only.

- `data-eu-prod` sets `allowedValues: [in:eu-locations]` with `inheritFromParent: true`:
  the merge allows **US and EU**. Wrong.
- Same values, `inheritFromParent: false`: **EU only**. Right: residency is a replacement,
  not an addition.

The opposite case. The org restricts IAM members to `C01abcd2e`. One project must also
accept a partner's customer `C07pq3rst`.

- `allowedValues: [C07pq3rst]` without inheritance: the partner is allowed and **your own
  staff are refused**. Wrong.
- With `inheritFromParent: true`: both. Right: an exception that adds is a merge.

Ask "does this exception add to the rule or replace it?" every time you write one.

### The platform baseline

Most GCP landing zones (l04) set something like this at the organization, with exceptions on
folders:

| Constraint | Setting | Why |
|---|---|---|
| `iam.allowedPolicyMemberDomains` | your customer ID(s) | no personal Gmail accounts or other companies in IAM |
| `iam.disableServiceAccountKeyCreation` | enforced | keys are the most common credential leak; use impersonation and federation |
| `storage.uniformBucketLevelAccess` | enforced | IAM only, no object ACLs nobody audits |
| `storage.publicAccessPrevention` | enforced | no public buckets, even by mistake |
| `compute.vmExternalIpAccess` | `denyAll`, named exceptions | egress through Cloud NAT, ingress through load balancers |
| `compute.skipDefaultNetworkCreation` | enforced | no auto-mode `default` network with permissive firewall rules |
| `compute.requireOsLogin` | enforced | SSH access through IAM, not metadata keys |
| `gcp.resourceLocations` | approved regions | residency and fewer places to look |
| `iam.automaticIamGrantsForDefaultServiceAccounts` | enforced | the default compute SA doesn't get Editor |

Exceptions go on the **lowest** node that needs them, and sandboxes get their own folder so
"relax it for experiments" is one policy, not twenty.

### Custom constraints

When no built-in constraint expresses the rule, write one. A **custom constraint** is a CEL
condition on the fields of a resource as the API sees it, for the resource types and methods
you list:

```yaml
name: organizations/123456789012/customConstraints/custom.gkePrivateNodes
resourceTypes:
- container.googleapis.com/Cluster
methodTypes:
- CREATE
- UPDATE
condition: "resource.privateClusterConfig.enablePrivateNodes == true"
actionType: ALLOW
displayName: GKE clusters use private nodes
description: Nodes get internal IPs only.
```

```bash
gcloud org-policies set-custom-constraint gke-private-nodes.yaml
```

- `actionType: ALLOW` means "allow only if the condition is true" (deny otherwise);
  `DENY` means "deny if true". Getting this backwards inverts the guardrail, and the CEL still
  reads correctly, which is why it survives review.
- Field names are the REST resource's (`privateClusterConfig.enablePrivateNodes`, not a
  `gcloud` flag). Only some services and resource types support custom constraints; the docs
  list them, and field coverage varies.
- Defining the constraint does nothing. You enforce it with a policy on
  `custom.gkePrivateNodes`, like a boolean.

### Rolling out safely: dry run

A new guardrail on a live org will break someone's pipeline. **Dry run** lets you see who
first. A policy can carry a `dryRunSpec` next to (or instead of) its `spec`:

```yaml
name: folders/210000000003/policies/custom.gkePrivateNodes
spec:
  rules:
  - enforce: false
dryRunSpec:
  rules:
  - enforce: true
```

The `spec` is enforced; the `dryRunSpec` is evaluated as if it were, and each would-be
violation is written to the audit logs instead of failing the call. The rollout: dry-run at
the org, read the violations for a week or two, fix or exempt the real offenders, enforce.
Dry run is supported for custom constraints and for a growing set of built-in ones; check the
docs for the current list and for the exact log fields to query. Google also offers a policy
simulator for org policy changes that replays recent activity; check whether it covers the
constraint you're changing.

### Where org policy sits among the guardrails

| Control | Answers | Example |
|---|---|---|
| IAM allow policy | who may call this API on this resource | devs can deploy to dev |
| IAM deny policy | who may never call it, whatever they're granted | nobody but admins creates keys |
| Organization policy | what configuration may exist | no external IPs, EU only |
| VPC Service Controls (l03) | from where, and to where, data may move through Google APIs | prod data can't be copied to a personal project |

A request has to pass all of them. When a developer says "I'm Owner and it says denied",
the message says which: a missing permission names a permission; an org policy names a
constraint; VPC Service Controls returns a violation reason and a unique ID (l03, l06).

## Try it

The challenge's `tools/orgpolicy.py` implements the evaluation above. Use it with the current
(broken) policy set:

```bash
cd challenge && ./setup.sh
python3 tools/orgpolicy.py effective projects/data-eu-prod gcp.resourceLocations
python3 tools/orgpolicy.py effective organizations/100000000001 gcp.resourceLocations
```

The first prints US *and* EU locations, and its `from:` line says why. Before reading on,
predict which change makes it EU only. Then:

```bash
python3 tools/orgpolicy.py effective projects/shop-dev iam.disableServiceAccountKeyCreation
python3 tools/orgpolicy.py check spec/cases.json --only c16
python3 tools/orgpolicy.py check spec/cases.json --only c07
```

`c07` grants `group:sre@example.com` on `shop-prod` and is refused. Find the policy value
that can never match, and the place in `model/hierarchy.json` that tells you what it should
be.

## Common mistakes

- **Domain names in `iam.allowedPolicyMemberDomains`.** The values are customer IDs; a domain
  name matches nothing and blocks everyone.
- **An exception without `inheritFromParent: true`** that was meant to add a value. It
  replaces the org's list.
- **A residency exception *with* `inheritFromParent: true`.** It adds EU to US instead of
  replacing it.
- **Instance short names in `compute.vmExternalIpAccess`.** The values are full resource
  names including the zone; move the VM to another zone and it is denied again.
- **A project-level `enforce: false`** quietly undoing an org guardrail. Booleans don't
  merge; the closest wins.
- **`actionType` backwards** on a custom constraint: compliant resources refused, the rest let
  through.
- **Expecting a policy to clean up.** Existing violations stay; detect them separately.
- **Enforcing first, measuring later.** Dry run exists so the first person to find the new
  rule isn't the on-call engineer at 2 a.m.

## AWS ↔ GCP

| Concern | Google Cloud | AWS |
|---|---|---|
| Configuration guardrail | organization policy constraints | SCP conditions (deny unless...), declarative policies for some services, Control Tower proactive controls |
| Custom rules on resource fields | custom constraints (CEL on the REST resource) | CloudFormation Hooks / Guard rules (proactive), Config rules (detective) |
| Data residency | `gcp.resourceLocations` | SCP deny on `aws:RequestedRegion` |
| No outside principals | `iam.allowedPolicyMemberDomains` | SCP/RCP conditions on `aws:PrincipalOrgID`, IAM Access Analyzer for external access |
| No long-lived keys | `iam.disableServiceAccountKeyCreation` | SCP deny on `iam:CreateAccessKey` |
| No public storage | `storage.publicAccessPrevention`, uniform bucket access | S3 Block Public Access at the account or organization level |
| Inheritance | merge or replace per node; booleans: closest wins | SCPs intersect down the OU tree; a child can only narrow |
| Trial run | `dryRunSpec`, policy simulator | none for SCPs; test in a sandbox OU |
| Existing violations | Asset Inventory, Security Command Center | AWS Config, Security Hub |

The model difference worth remembering: an AWS SCP lower in the tree can only remove
permissions, never restore them. A GCP org policy lower in the tree can loosen what the org
set (replace, reset, `enforce: false`). That flexibility is useful for exceptions and is
exactly why who holds `orgpolicy.policyAdmin` matters.

## Check yourself

1. The org enforces `iam.disableServiceAccountKeyCreation`. A project sets `enforce: false`.
   Can a project owner there create a key? What would stop it, if you wanted no exceptions?
2. The org allows `in:us-locations` for `gcp.resourceLocations`. A folder sets
   `allowedValues: [europe-west1]` with `inheritFromParent: true`. Where can a project in that
   folder create a bucket?
3. Why does `iam.allowedPolicyMemberDomains` take `C01abcd2e` rather than `example.com`, and
   what happens to existing bindings for an outside user when you enforce it?
4. A developer with `roles/owner` gets `FAILED_PRECONDITION` creating a VM. What do you read
   in the error, and what do you check next?
5. Write, in words, a custom constraint for "Cloud Run services must not allow unauthenticated
   ingress" and say which `actionType` you'd use and why.
6. You want to forbid external IPs everywhere, but three teams use them today. Describe the
   rollout.

<details>
<summary>Answers</summary>

1. Yes: booleans don't merge, so the project's `enforce: false` wins. To allow no exceptions,
   remove that policy and don't grant `orgpolicy.policyAdmin` below the org; an IAM deny
   policy on `iam.googleapis.com/serviceAccountKeys.create` (l01) also holds regardless of
   org policy.
2. US locations and `europe-west1`: inheritance merges the folder's value with the org's
   list.
3. The constraint matches the Cloud Identity directory (customer) that owns a principal, and
   a domain can be one of several in a customer; the ID is what IAM can check. Enforcement is
   not retroactive: existing bindings stay until removed, but new grants to outside
   principals fail.
4. The constraint name in the message, then the effective policy on that project
   (`gcloud org-policies describe CONSTRAINT --project=P --effective`) and where it comes from
   (`list` on each ancestor). The fix is a design question: comply, or an exception on the
   lowest node.
5. Resource type `run.googleapis.com/Service`, methods CREATE and UPDATE, a condition on the
   service's ingress or IAM-related field (check which fields custom constraints expose for
   Cloud Run), `actionType: DENY` when the condition describes the forbidden state, or
   `ALLOW` when it describes the compliant one. Either works if the condition matches it;
   prefer the one that reads as the rule you'd say aloud.
6. Policy at the org with `denyAll` in a `dryRunSpec` (spec unchanged), read the dry-run
   violations, list the instances that really need public IPs, set a project-level
   `allowedValues` exception for exactly those full instance names (replace, not merge, since
   the org will deny all), then move the org's `denyAll` into `spec`. Alert on new dry-run
   violations so the list doesn't grow quietly.

</details>

## The challenge

[challenge/](challenge/): example.com's guardrails exist but don't do what the security team
signed off: staff can't be granted IAM on prod, the EU project accepts US buckets, the edge
proxies can't get public IPs, one project still allows SA keys, and a custom GKE constraint
lets exactly the wrong clusters through. Fix the policy set and the custom constraint so 40
proposed operations (18 held out) are decided as specified, including two folders that must
see the GKE rule only in dry run.

## Optional: on a real project ☁

Not graded. Needs an organization where you hold `roles/orgpolicy.policyAdmin` on a test
project or folder (a sandbox folder is ideal). Cost: nothing for the policies; delete any
resource you create.

1. On the test project, set `gcp.resourceLocations` to `in:eu-locations` (no inheritance) and
   run `gcloud storage buckets create gs://BUCKET --location=us-central1 --project=PROJECT`.
   Read the error.
2. `gcloud org-policies describe gcp.resourceLocations --project=PROJECT --effective`, then
   the same without `--effective`. Explain the difference.
3. If your org supports dry run for a constraint you care about, put it in a `dryRunSpec` on
   the project, trigger a violation, and find the dry-run entry in Logs Explorer.
4. Teardown: `gcloud org-policies reset gcp.resourceLocations --project=PROJECT` (or
   `delete`), and remove any dry-run policy you set.

## Further reading

- *Official Google Cloud Certified Professional Cloud Security Engineer Exam Guide*, 2nd ed.
  (Chowdhary, Kulkarni): ch 4 (organization policy constraints, the evaluation rules, policy
  design and pitfalls).
- *Google Cloud Certified Professional Cloud Network Engineer Guide* (Ipsale, Gilioli): ch 3
  (the constraints that shape VPC design: default networks, external IPs, Shared VPC).
- Organization Policy overview: <https://cloud.google.com/resource-manager/docs/organization-policy/overview>
- Understanding hierarchy evaluation: <https://cloud.google.com/resource-manager/docs/organization-policy/understanding-hierarchy>
- Constraints reference: <https://cloud.google.com/resource-manager/docs/organization-policy/org-policy-constraints>
- Custom constraints: <https://cloud.google.com/resource-manager/docs/organization-policy/creating-managing-custom-constraints>
- Dry run: <https://cloud.google.com/resource-manager/docs/organization-policy/dry-run-policy>
- Domain-restricted sharing: <https://cloud.google.com/resource-manager/docs/organization-policy/restricting-domains>
