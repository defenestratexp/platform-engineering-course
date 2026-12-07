# f09 challenge: be the policy engine

**Type:** build to a contract (exact decisions). **Time:** 45-75 minutes. **Needs:** a text
editor and `jq` if you like. No cloud account, no spend.

## The task

You are given a small AWS organization and a small Google Cloud organization as JSON, and 30
API requests. For each request, decide what the cloud would do, **and why**, by writing one
code per scenario in [`answers.txt`](answers.txt).

| File | What it holds |
|---|---|
| `fixtures/aws/organization.json` | accounts and the SCPs attached to each |
| `fixtures/aws/iam.json` | groups, users and roles: identity policies, permissions boundaries, trust policies |
| `fixtures/aws/resource-policies.json` | S3 bucket policies, and which account owns each bucket |
| `fixtures/aws/eks.json` | an EKS cluster with IRSA, its node role, its service accounts |
| `fixtures/gcp/hierarchy.json` | organization, folders, projects, buckets |
| `fixtures/gcp/groups.json` | group membership |
| `fixtures/gcp/roles.json` | the permissions in each role (the ones that matter here) |
| `fixtures/gcp/allow-policies.json` | role bindings, per resource |
| `fixtures/gcp/deny-policies.json` | IAM deny policies, per resource |
| `fixtures/gcp/gke.json` | a GKE cluster with Workload Identity Federation, node pools, Kubernetes service accounts |
| `scenarios.json` | the 30 requests |

## The evaluation model

Real clouds have more inputs than this (session policies, resource control policies, VPC
endpoint policies, IAM conditions, principal access boundaries). The fixtures use none of
those, so the model below gives the same answer the cloud would. Your code is the **first
step that decides** the request.

### AWS

0. **Workload scenarios only: find the principal.** A pod whose Kubernetes service account
   has an `eks.amazonaws.com/role-arn` annotation gets that role through IRSA, by calling
   `sts:AssumeRoleWithWebIdentity` with a token from the cluster's OIDC issuer whose subject
   (`sub`) is `system:serviceaccount:<namespace>:<name>` and whose audience (`aud`) is
   `sts.amazonaws.com`. If the role's trust policy does not accept
   that token, the answer is **`CANNOT_ASSUME`** (assume the SDK does not fall back to other
   credentials). A pod with no annotation gets the node's instance role.
1. If **any** applicable policy (the account's SCPs, the bucket policy, the identity
   policies, the permissions boundary) has a `Deny` statement that matches the request,
   **`EXPLICIT_DENY`**.
2. If the SCPs of the **principal's** account don't allow the action,
   **`SCP_IMPLICIT_DENY`**.
3. If the resource is in the **same account** as the principal and the resource's policy
   allows this principal, **`ALLOW`**.
4. If no identity policy (attached to the principal or to a group it's in) allows it,
   **`IMPLICIT_DENY`**.
5. If the principal has a permissions boundary and the boundary doesn't allow it,
   **`BOUNDARY_IMPLICIT_DENY`**.
6. If the resource is in a **different account**, its resource policy must also allow this
   principal; if it doesn't, **`IMPLICIT_DENY`**.
7. **`ALLOW`**.

A statement matches when its `Action` (or `NotAction`), its `Resource` and, for a resource
policy, its `Principal` all match, and every `Condition` is true. Wildcards: `*` matches any
characters. Conditions: `StringEquals` / `StringNotEquals` compare the request's key; `Bool`
is false when the key is absent; the `...IfExists` form is **true** when the key is absent.

### GCP

0. **Workload scenarios only: find the principal.** On a node pool that runs the GKE metadata
   server (`GKE_METADATA`):
   - a Kubernetes service account annotated with `iam.gke.io/gcp-service-account` acts as
     that Google service account **if** the service account's own allow policy grants
     `roles/iam.workloadIdentityUser` to
     `serviceAccount:<workload-pool>[<namespace>/<ksa>]`. If it doesn't,
     **`CANNOT_IMPERSONATE`**.
   - a Kubernetes service account with no annotation acts as itself, the principal
     `principal://iam.googleapis.com/projects/<project-number>/locations/global/workloadIdentityPools/<workload-pool>/subject/ns/<namespace>/sa/<ksa>`.

   On a node pool with `GCE_METADATA`, every pod acts as the **node's** service account,
   whatever its annotations say.
1. If a deny policy on the resource **or any ancestor** denies the permission to the
   principal (`principalSet://goog/public:all` means everyone) and the principal isn't
   listed in `exceptionPrincipals`, **`DENY_POLICY`**.
2. If any binding on the resource **or any ancestor** (bucket, project, folder, organization)
   grants the principal, directly or through a group, a role that contains the permission,
   **`ALLOW`**.
3. **`NO_BINDING`**.

## Done when

`./verify.sh` prints PASS. It tells you how many AWS and how many GCP answers are wrong, not
which ones.

## Rules

- Work each scenario on paper (or in `MY-NOTES.md`): principal, then every policy that
  applies, in the order above. Don't guess-and-check against `verify.sh`; changing answers
  one at a time until the count drops teaches nothing.
- Don't edit `fixtures/`, `scenarios.json` or `verify.sh`.
- Optional, for extra credit: write a small evaluator (Go or Python) over the fixtures that
  produces `answers.txt`. If its output passes, it implements the model correctly for these
  cases. Keep it in `challenge/work/`.
