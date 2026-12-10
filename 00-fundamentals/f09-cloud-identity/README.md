# f09 Cloud identity: AWS and GCP side by side

By the end you can take any "access denied" in AWS or Google Cloud, name the principal that
actually made the request, list every policy that applies to it, and say which one decided
the outcome. You can also explain how a pod on EKS or GKE gets a cloud identity, and what
breaks when that chain is wrong.

## Why it matters on a platform team

Platform teams own the identity plumbing: the roles CI deploys with, the identities
workloads run as, the guardrails at the organization level. Most cloud permission bugs are
not missing permissions. They are the right permission on the **wrong principal**, at the
**wrong level** of the hierarchy, or **overridden** by a deny someone else wrote. Knowing the
evaluation logic turns a day of trial-and-error into ten minutes of reading.

## Concepts

### Principals, policies, bindings

Three words cover both clouds:

- A **principal** is who is asking: a human user, a group, or a workload identity (an AWS
  IAM role, a Google service account).
- A **permission** is one action on one kind of resource: `s3:GetObject`,
  `storage.objects.get`.
- A **policy** decides which principals have which permissions on which resources.

The clouds differ most in **where the policy is attached**:

- **AWS attaches most policy to the principal.** An identity policy on a role says "this
  role may do these actions on these resources". Some resources (S3 buckets, KMS keys,
  SQS queues, Secrets Manager secrets) can also have a **resource policy** saying "these
  principals may do these actions on me".
- **GCP attaches all policy to the resource.** An **allow policy** on a project, folder,
  bucket or service account is a list of **bindings**: each binding is one **role** (a named
  set of permissions) and the **members** who get it. There is no policy "on" a user; to know
  what a user can do, you look at bindings across the hierarchy.

### AWS: principals

- **IAM users**: long-term identities with passwords and/or access keys. Mostly replaced by
  federated SSO for humans and roles for workloads.
- **IAM groups**: collections of users, so policies can be attached once. A group is not a
  principal you can name in a resource policy.
- **IAM roles**: identities with no long-term credentials. Someone **assumes** a role by
  calling AWS STS (`sts:AssumeRole`, `AssumeRoleWithWebIdentity`, `AssumeRoleWithSAML`) and
  gets temporary credentials. Every role has two policies of different kinds:
  - a **trust policy**: who may assume it (a resource policy on the role itself);
  - **permission policies**: what the role may do once assumed.
- An **AWS account** is the unit of ownership and isolation. Accounts are grouped into
  **organizational units** (OUs) in an **AWS Organization**.

### AWS: how a request is evaluated

When a request arrives, AWS collects every policy that applies and evaluates them together.
In outline (the official flowchart has a few more boxes):

1. **Default deny.** Everything starts denied.
2. **Explicit deny wins.** If any applicable policy (SCP, resource control policy, resource
   policy, identity policy, permissions boundary, session policy) has a matching `Deny`, the
   request is denied. Nothing can override it.
3. **Service control policies (SCPs)** from AWS Organizations must allow the action, at every
   level from the root to the account. SCPs never grant anything; they set the maximum for
   every principal in member accounts (including the account's root user). An action an SCP
   doesn't allow is denied even for an administrator.
4. **Resource policy.** If the resource is in the **same account** and its policy allows the
   principal, that is enough on its own.
5. **Identity policies** on the principal (and its groups) must allow it.
6. **Permissions boundary.** If the principal has one, it must also allow the action. A
   boundary is a cap on what identity policies can grant; it grants nothing itself.
7. **Session policies**, if passed when the role was assumed, cap the session the same way.

**Cross-account access needs both sides.** If a role in account A reads a bucket in account
B, A's identity policy must allow it *and* B's bucket policy must allow A's role. Each
account controls its own half.

A statement matches when the action, the resource ARN and the conditions all match. The
details that catch people:

- `s3:ListBucket` acts on the **bucket** ARN (`arn:aws:s3:::name`); `s3:GetObject` acts on
  **object** ARNs (`arn:aws:s3:::name/*`). A policy with only `name/*` can read objects but
  not list them.
- `NotAction` with `Deny` means "deny everything except these". It's how region guardrails
  exempt global services like IAM.
- A condition on a key that is absent from the request is false, except with the `IfExists`
  suffix, where it's true. `BoolIfExists aws:MultiFactorAuthPresent false` therefore also
  catches requests made with long-term access keys, which don't carry the key at all.

The error message helps more than people expect. Recent AWS services say *which kind* of
policy denied you: `... because no identity-based policy allows the s3:ListBucket action`, or
`... with an explicit deny in a service control policy`.

### GCP: principals

- **Google accounts** (`user:alice@example.com`), usually managed through Cloud Identity or
  Google Workspace.
- **Google groups** (`group:sre@example.com`). Grant to groups, not individuals.
- **Service accounts** (`serviceAccount:app@my-project.iam.gserviceaccount.com`): identities
  for workloads. A service account is also a **resource**: its own allow policy says who may
  act as it (`roles/iam.serviceAccountUser` to attach it to a VM or job,
  `roles/iam.serviceAccountTokenCreator` to mint tokens for it, `roles/iam.workloadIdentityUser`
  for GKE workloads).
- **Federated identities** (`principal://...` and `principalSet://...`) from workload
  identity pools: identities from outside Google (GitHub Actions, AWS, Kubernetes) that can be
  granted roles directly.

### GCP: the resource hierarchy and inheritance

```
organization (example.com)
  └── folder (prod)
        └── project (shop-prod)
              └── resources (buckets, VMs, secrets ...)
```

An allow policy can be attached at any level. **A binding applies to the resource it's on and
everything below it.** The effective policy on a bucket is the union of the bindings on the
bucket, its project, every folder above, and the organization. Consequences:

- You can't take away at a lower level what was granted higher up. A binding on the
  organization reaches every bucket in it.
- To find out why someone has access, walk **up** from the resource. To find out what a
  binding grants, walk **down**.
- Inheritance is why `roles/owner` or `roles/editor` at the org or folder level is a
  security incident waiting to happen.

### GCP: roles

- **Basic roles**: `roles/owner`, `roles/editor`, `roles/viewer`. Very broad, from before
  fine-grained IAM. Avoid them outside sandboxes.
- **Predefined roles**: maintained by Google per service, such as
  `roles/storage.objectViewer` or `roles/secretmanager.secretAccessor`.
- **Custom roles**: your own permission lists, defined at the organization or project level.

**Why `roles/viewer` doesn't let you read objects.** The Viewer role is about seeing
*configuration*: it includes permissions such as listing buckets and reading project
metadata, but not `storage.objects.get`, the permission to read object **data**. Data access
is deliberately separate, granted by roles like `roles/storage.objectViewer`. (In buckets
that still use the default "convenience" bindings, project viewers can get some legacy
bucket-level access, which muddies this; with uniform bucket-level access and those bindings
removed, Viewer gives no object reads at all.) The same split exists in other services:
BigQuery metadata versus table data, Secret Manager secret metadata versus
`secretmanager.versions.access`.

### GCP: deny policies

**IAM deny policies** are separate from allow policies. They're attached to an organization,
folder or project, name principals and permissions to deny (with optional exceptions), and
are **evaluated before** allow policies. A denied permission can't be granted back by any
binding. Deny policies write permissions in a different form:
`storage.googleapis.com/objects.delete` rather than `storage.objects.delete`.

Organization-wide guardrails also come from **Organization Policy** constraints (for
example "no public buckets", "only these regions"). Those restrict how resources may be
configured, not who may call an API, so they are not IAM, but they produce similar-looking
"permission" errors.

### Workload identity: how code gets credentials

Code should never carry a long-term key. Each platform gives workloads a way to get
short-lived credentials for an identity.

**AWS, EC2 and nodes: instance profiles.** An instance profile attaches a role to an EC2
instance. The SDK fetches temporary credentials for that role from the **instance metadata
service** (IMDS, `169.254.169.254`). On EKS, every pod on a node can reach the node's role
this way unless you block it, typically with IMDSv2 and a hop limit of 1, which stops
containers on bridged networks from reaching it.

**AWS, EKS pods: IRSA.** IAM Roles for Service Accounts:

1. The cluster has an **OIDC issuer**; you register it in IAM as an OIDC identity provider.
2. You annotate a Kubernetes service account with `eks.amazonaws.com/role-arn`.
3. A webhook injects into pods using that service account a **projected service account
   token** (audience `sts.amazonaws.com`) and the env vars `AWS_ROLE_ARN` and
   `AWS_WEB_IDENTITY_TOKEN_FILE`.
4. The SDK calls `sts:AssumeRoleWithWebIdentity` with the token. STS checks the role's
   **trust policy**, whose conditions should pin `sub` to
   `system:serviceaccount:<namespace>:<name>`.

A pod in a different namespace with the same service account name produces a different
`sub`, so the trust policy rejects it.

**AWS, EKS pods: EKS Pod Identity.** The newer option. An **association** in the EKS API maps
(cluster, namespace, service account) to a role. An agent DaemonSet on each node hands out
credentials. The role trusts the service principal `pods.eks.amazonaws.com` rather than a
per-cluster OIDC provider, so one role can be reused across clusters without editing its
trust policy for each.

**GCP, VMs: attached service accounts.** A VM runs as one service account; the metadata
server (`metadata.google.internal`) issues tokens for it.

**GCP, GKE pods: Workload Identity Federation for GKE.** With it enabled, the cluster gets a
**workload pool** `PROJECT_ID.svc.id.goog`, and node pools run the **GKE metadata server**,
which intercepts a pod's metadata requests. A pod's identity is then one of:

- **Its Kubernetes service account directly**, as the principal
  `principal://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/NAMESPACE/sa/KSA`.
  Grant roles to that principal on the resources it needs.
- **A Google service account it impersonates.** Two pieces, both required:
  1. the KSA annotation `iam.gke.io/gcp-service-account: GSA_EMAIL`;
  2. a binding of `roles/iam.workloadIdentityUser` **on the Google service account**, for the
     member `serviceAccount:PROJECT_ID.svc.id.goog[NAMESPACE/KSA]`.

  The annotation says "I want to be this GSA"; the binding is the GSA agreeing. Missing either
  one, the pod can't get a token for the GSA.

**The node service account.** Nodes themselves run as a Google service account (by default
the Compute Engine default service account, which historically had the broad Editor role).
On a node pool **without** the GKE metadata server, pods get the node's identity, whatever
their annotations say. Give nodes a minimal service account of their own (logging,
monitoring, pulling images; GKE offers `roles/container.defaultNodeServiceAccount` for this)
and make sure every node pool runs the GKE metadata server.

### Least privilege, in practice

- Grant to **groups and workload identities**, never to individual people for production.
- Grant **at the lowest level** that works: the bucket, not the project; the project, not
  the folder.
- Prefer **predefined or custom fine-grained roles** to basic roles and `*` actions.
- Separate **who can change permissions** (IAM admin, `iam:PassRole`,
  `iam.serviceAccounts.actAs`, `iam.serviceAccountTokenCreator`) from who uses them: those
  are escalation paths.
- Use the tools that read actual usage: **IAM Access Analyzer** (AWS) for unused access and
  policy generation, **IAM Recommender** (GCP) for role reductions.
- Put guardrails at the top (SCPs, deny policies, organization policies) for the few things
  that must never happen, and keep everything else in normal grants.

## AWS ↔ GCP mapping

| Concept | AWS | GCP |
|---|---|---|
| Top of the tree | Organization | Organization |
| Grouping | Organizational unit (OU) | Folder |
| Unit of isolation and billing | Account | Project |
| Human identity | IAM Identity Center user, or IAM user | Google account (Cloud Identity / Workspace) |
| Group | IAM group (not usable as a principal in resource policies) | Google group (usable in any binding) |
| Workload identity | IAM role | Service account |
| Become a workload identity | `sts:AssumeRole` (governed by the role's trust policy) | Impersonation: `roles/iam.serviceAccountTokenCreator` / `iam.serviceAccountUser` on the SA |
| Where permissions are written | Identity policies on principals, plus resource policies | Allow policies (bindings) on resources only |
| Bundle of permissions | Managed policy (AWS-managed or customer-managed) | Role (predefined or custom) |
| Inheritance | None between accounts; SCPs flow down OUs | Bindings flow down org → folder → project → resource |
| Explicit deny | `Deny` statement in any policy | IAM deny policy (separate from allow policies) |
| Org-wide permission ceiling | SCP (and RCP for resources) | IAM deny policies; Organization Policy constraints for configuration |
| Per-principal ceiling | Permissions boundary | Principal access boundary policy (closest equivalent) |
| VM identity | Instance profile (role via IMDS) | Attached service account (via metadata server) |
| Pod identity | IRSA, or EKS Pod Identity | Workload Identity Federation for GKE |
| Pod identity config | SA annotation `eks.amazonaws.com/role-arn` + role trust policy (IRSA); or a Pod Identity association | KSA annotation `iam.gke.io/gcp-service-account` + `roles/iam.workloadIdentityUser` on the GSA; or grant to the KSA principal directly |
| "Who can do what" tooling | IAM Access Analyzer, policy simulator | Policy Analyzer, IAM Recommender, Policy Troubleshooter |

The mapping is approximate in one important way: an AWS role is a principal that you
*become*, with its own permissions; a GCP service account is a principal you *act as*, and
it's also a resource with its own allow policy.

## Try it

**1. Read policies with jq.** The challenge fixtures are realistic policy documents. From
this lesson's directory:

```bash
cd challenge/fixtures
# every Deny statement in the AWS fixtures, wherever it lives
jq -c '.. | objects | select(.Effect? == "Deny")' aws/*.json
# every role a given member holds, and where it's bound
jq -r 'to_entries[] | .key as $res | .value[]? | select(.members | index("user:dave@example.com")) | "\($res) \(.role)"' gcp/allow-policies.json
# which roles carry a permission
jq -r 'to_entries[] | select(.value | arrays | index("storage.objects.get")) | .key' gcp/roles.json
```

Explain each output in one sentence before moving on.

**2. Walk the hierarchy.** Using `gcp/hierarchy.json`, write down the chain of parents for
`buckets/shop-prod-invoices`. Then, for each level, list its bindings from
`allow-policies.json`. That union is the bucket's effective allow policy.

**3. If you have cloud credentials (optional, free).** These only read metadata:

```bash
# AWS: evaluate a policy document (write one to policy.json) without attaching it
aws iam simulate-custom-policy \
  --policy-input-list file://policy.json \
  --action-names s3:GetObject s3:ListBucket \
  --resource-arns 'arn:aws:s3:::example-bucket/report.csv'

# GCP: list the storage permissions in the Viewer role
gcloud iam roles describe roles/viewer --format=json \
  | jq '[.includedPermissions[] | select(startswith("storage."))]'
```

## Common mistakes

- **Fixing the wrong principal.** On EKS, a pod without IRSA quietly uses the node role; on
  GKE, a pod on a pool without the GKE metadata server uses the node service account. You
  add permissions to the role you *think* the pod has, and nothing changes. Check first:
  `aws sts get-caller-identity` or the GCP token info, from inside the pod.
- **Granting at the wrong level.** A binding on project `shop-dev` does nothing for a bucket
  in `shop-prod`; an identity policy on `name/*` does nothing for `s3:ListBucket`.
- **Expecting an allow to beat a deny.** An explicit `Deny`, an SCP, or a GCP deny policy wins
  over every allow.
- **Viewer for data.** `roles/viewer` (and the AWS `ViewOnlyAccess` policy) are for
  configuration, not data.
- **Only half the cross-account setup.** The bucket policy grants your role, but your role's
  identity policy doesn't mention the bucket (or the reverse). Error:
  `AccessDenied`, and the message names the missing identity-based or resource-based policy.
- **Trust policy `sub` mismatch** after moving a workload to a new namespace:
  `Not authorized to perform sts:AssumeRoleWithWebIdentity`.
- **Annotation without the binding** on GKE: the pod's token requests fail with a message
  about the service account lacking `iam.serviceAccounts.getAccessToken` permission.

## Check yourself

1. An admin role with `"Action": "*"` in a member account gets `AccessDenied` creating a
   DynamoDB table. Name two policy types that could cause it.
2. A role in account A has an identity policy allowing `s3:GetObject` on a bucket in account
   B. Reads fail. What's missing?
3. Why might a user with `roles/viewer` on the organization be unable to download an object?
4. List the two pieces of configuration that let a GKE pod act as a Google service account,
   and say who owns each piece.
5. A pod on EKS has no `eks.amazonaws.com/role-arn` annotation, yet it can read some S3
   objects. How?
6. Where would you put a rule that nobody, not even project owners, may delete objects in an
   invoices bucket, on each cloud?

<details>
<summary>Answers</summary>

1. An SCP that doesn't allow (or explicitly denies) `dynamodb:CreateTable`, a permissions
   boundary that doesn't allow it, or an explicit `Deny` in any policy (including a region
   guardrail). Identity policies can't override any of these.
2. The bucket policy in account B must allow account A's role (or account A). Cross-account
   access needs an allow on both sides.
3. Viewer covers configuration and metadata, not object data. Reading object contents needs
   `storage.objects.get`, from a role like `roles/storage.objectViewer`.
4. The annotation `iam.gke.io/gcp-service-account` on the Kubernetes service account (owned
   by whoever owns the namespace); and the `roles/iam.workloadIdentityUser` binding on the
   Google service account for `serviceAccount:PROJECT.svc.id.goog[NS/KSA]` (owned by whoever
   controls IAM on that service account). Both are needed.
5. It uses the node's instance role through the instance metadata service, and that role (or
   a bucket policy naming it) allows the read. That's exactly why the node role should be
   minimal and IMDS access from pods restricted.
6. AWS: an explicit `Deny` for `s3:DeleteObject` in the bucket policy (with a tightly scoped
   exception, if any), or an SCP for the whole account; S3 Object Lock for real immutability.
   GCP: an IAM deny policy on the project or folder denying
   `storage.googleapis.com/objects.delete`, with exception principals; a bucket retention
   policy for real immutability.

</details>

## Further reading

- AWS policy evaluation logic (with the flowchart):
  <https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_evaluation-logic.html>
- Cross-account policy evaluation:
  <https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_evaluation-logic-cross-account.html>
- Service control policies:
  <https://docs.aws.amazon.com/organizations/latest/userguide/orgs_manage_policies_scps.html>
- IRSA: <https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html>
- EKS Pod Identity: <https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html>
- Google Cloud IAM overview: <https://cloud.google.com/iam/docs/overview>
- Resource hierarchy and policy inheritance:
  <https://cloud.google.com/resource-manager/docs/cloud-platform-resource-hierarchy>
- IAM roles for Cloud Storage (basic vs predefined roles):
  <https://cloud.google.com/storage/docs/access-control/iam-roles>
- Deny policies: <https://cloud.google.com/iam/docs/deny-overview>
- Workload Identity Federation for GKE:
  <https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity>
