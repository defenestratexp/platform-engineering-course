# l06 Zero trust on the cloud: GCP first, AWS alongside

By the end you can map each zero-trust control to its Google Cloud service (IAP and access
levels for people, Workload Identity Federation for workloads and CI, VPC Service Controls
for data, Binary Authorization for what may run), write them in Terraform, review a
configuration for the holes that turn each one into a formality, and name the AWS
equivalent of each.

The earlier lessons cover pieces of this in depth; this one puts them together as a zero
trust design and doesn't repeat them:
[09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/) (workload identity on
GKE and EKS), [18/l01](../../18-gcp-foundations/l01-hierarchy-and-iam/) (IAM),
[18/l03](../../18-gcp-foundations/l03-networking/) (firewalls and VPC Service Controls),
[11/l03](../../11-devsecops/l03-supply-chain/) (signing and Binary Authorization) and
[11/l04](../../11-devsecops/l04-hardening-clusters-and-workloads/) (cluster hardening).

## Why it matters on a platform team

On GCP the zero-trust controls are managed services you switch on and configure, which
makes them easy to adopt and just as easy to adopt badly: IAP granted to the whole domain,
access levels that are IP allow lists, Workload Identity on the cluster but service
account keys still in Secrets, a VPC Service Controls perimeter left in dry run for a
year, Binary Authorization in audit mode. Each still shows up as "enabled" in a
compliance spreadsheet. Platform teams write these in Terraform, so reviewing them is a
plan-reading skill. That's the challenge.

## Concepts

### The map

| Zero-trust need | Google Cloud | AWS |
|---|---|---|
| People to web apps, per request, no VPN | **Identity-Aware Proxy** (IAP) on load balancers, Cloud Run, App Engine | **Verified Access** |
| Device and context in the decision | **Access Context Manager** access levels (IP, region, device policy via Endpoint Verification); **Chrome Enterprise Premium** for device-based levels | Verified Access device trust providers |
| Admin access to VMs and nodes | **IAP TCP forwarding** + OS Login (no public IPs, no open SSH) | Systems Manager Session Manager, EC2 Instance Connect Endpoint |
| Pods to cloud APIs, no keys | **Workload Identity Federation for GKE** | **EKS Pod Identity**, IRSA |
| CI and other clouds to cloud APIs, no keys | **Workload Identity Federation** (OIDC, SAML, X.509 for some sources) | IAM OIDC providers + `AssumeRoleWithWebIdentity`; **IAM Roles Anywhere** (X.509) |
| Data can't leave even with valid credentials | **VPC Service Controls** perimeters | data perimeters: SCPs, resource control policies, VPC endpoint policies |
| Only trusted images run | **Binary Authorization** | no first-party equivalent for EKS; admission policy (Kyverno, Gatekeeper, Ratify) with signatures; ECR image signing with AWS Signer |
| Org-wide guardrails | Organization Policy constraints (e.g. disable SA key creation) | Service control policies |

### People: IAP and access levels

IAP sits in front of a backend (a load balancer's backend service, Cloud Run service, App
Engine app) and allows a request only if the caller holds
`roles/iap.httpsResourceAccessor` on that resource. Like every IAM grant, it can carry an
**IAM condition**, and IAP-specific conditions can require an **access level**:

```hcl
resource "google_iap_web_backend_service_iam_member" "wiki" {
  project             = var.project_id
  web_backend_service = "wiki-backend"
  role                = "roles/iap.httpsResourceAccessor"
  member              = "group:wiki-users@example.com"
  condition {
    title      = "managed-devices-only"
    expression = "\"accessPolicies/${var.policy}/accessLevels/corp_device\" in request.auth.access_levels"
  }
}
```

An **access level** lives in the organization's Access Context Manager policy. A *basic*
level combines conditions: `ip_subnetworks`, `regions`, `members`, and a `device_policy`
(screen lock, encryption status, OS constraints, corporate ownership, admin approval),
evaluated from the device inventory that Endpoint Verification reports. Using device
attributes is a Chrome Enterprise Premium capability (the product formerly called
BeyondCorp Enterprise). An access level built only from IP ranges is the office network
again, so treat `ip_subnetworks` in a user-facing level as a smell.

Behind IAP, the backend should accept traffic only from the load balancer (firewall rules
for Google's front-end ranges) and should verify the signed `x-goog-iap-jwt-assertion`
header (audience and signature) rather than trusting the plain
`x-goog-authenticated-user-email`, exactly the "way around the proxy" hole from l05.

**IAP TCP forwarding** tunnels SSH, RDP or any TCP port to VMs without public IPs. The VM's
firewall must allow the port only from `35.235.240.0/20` (IAP's forwarding range), and the
user needs `roles/iap.tunnelResourceAccessor` (with conditions if you like) and, with OS
Login, a login role. A firewall rule allowing `tcp:22` from `0.0.0.0/0` defeats it.

### Workloads: Workload Identity Federation for GKE

With Workload Identity Federation for GKE on (the cluster's `workload_pool` is
`PROJECT_ID.svc.id.goog`, and node pools run the **GKE metadata server**,
`workload_metadata_config.mode = "GKE_METADATA"`), a pod's Kubernetes ServiceAccount is a
principal Google IAM understands. Two ways to grant it access:

- **Directly** (preferred now): grant the role on the resource to
  `principal://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/NAMESPACE/sa/KSA`.
- **Through a Google service account:** let the KSA impersonate it with
  `roles/iam.workloadIdentityUser` for member
  `serviceAccount:PROJECT_ID.svc.id.goog[NAMESPACE/KSA]`, annotate the KSA, and grant the
  Google service account the role. Still needed for a few services that don't accept
  federated principals.

What breaks it: node pools still on `GCE_METADATA` (pods read the **node's** service
account token from the metadata server, so every pod has the node's permissions), node
service accounts with broad roles "so things just work", and service account **keys**
(long-lived, usable from anywhere, often leaked). Enforce "no keys" with the organization
policy constraint that disables service account key creation.

### CI and other clouds: Workload Identity Federation

External workloads (GitHub Actions, GitLab, another cloud, a SPIRE-issued identity) can
exchange their own short-lived token for a short-lived Google credential, with no key. A
**workload identity pool** holds **providers**; each provider trusts one issuer and has:

- an **attribute mapping** from the external token's claims (`assertion.*`) to Google
  attributes (`google.subject`, `attribute.repository`, ...);
- an **attribute condition**, a CEL expression every token must satisfy to be accepted at
  all.

Then IAM grants go to principals in the pool: one subject
(`principal://.../workloadIdentityPools/POOL/subject/SUBJECT`) or a set by attribute
(`principalSet://.../workloadIdentityPools/POOL/attribute.repository/OWNER/REPO`).

The classic hole: a provider for GitHub's issuer (`https://token.actions.githubusercontent.com`)
with **no attribute condition**, and a grant to `principalSet://.../POOL/*`. GitHub issues
tokens to every workflow in every repository in the world, so that grant trusts all of
them. Restrict at both layers: an attribute condition naming your organization or
repository (and branch, for deploy rights), and grants to the narrowest principal set.
GitHub's numeric `repository_id` and `repository_owner_id` claims are safer to match than
names, which can be deleted and re-registered by someone else.

```hcl
attribute_condition = "assertion.repository == \"${var.ci_repository}\" && assertion.ref == \"refs/heads/main\""
```

### Data: VPC Service Controls

IAM answers "may this identity call this API?". **VPC Service Controls** add "and is the
call coming from inside the perimeter?". A **service perimeter** names projects and the
**restricted services** (Cloud Storage, BigQuery, ...) whose data must stay inside. Calls to
those services from outside (another project, the internet, a stolen key used from a
laptop) are refused even with valid IAM, and copying data from inside to a bucket outside
fails. **Ingress and egress rules** open specific, identity-scoped paths; access levels can
admit specific clients.

A perimeter has an enforced configuration (`status`) and an optional dry-run one (`spec`,
with `use_explicit_dry_run_spec`). Dry run logs what *would* be blocked without blocking:
the right way to start, and the wrong place to stay. [18/l03](../../18-gcp-foundations/l03-networking/)
covers the mechanics and the classic "IAM allows it but VPC-SC refuses" debugging.

### What runs: Binary Authorization

Binary Authorization makes GKE (and Cloud Run) admit only images that satisfy a policy,
typically "has an attestation from the CI attestor", i.e. signed by the pipeline that
built and tested it ([11/l03](../../11-devsecops/l03-supply-chain/)). The policy:

- `default_admission_rule` (and optional per-cluster rules): `evaluation_mode` is
  `ALWAYS_ALLOW`, `ALWAYS_DENY` or `REQUIRE_ATTESTATION` (with `require_attestations_by`);
  `enforcement_mode` is `ENFORCED_BLOCK_AND_AUDIT_LOG` or `DRYRUN_AUDIT_LOG_ONLY`.
- `global_policy_evaluation_mode = "ENABLE"` lets Google-maintained system images through
  without listing them.
- `admission_whitelist_patterns` exempt images by name pattern. An exemption like
  `docker.io/*` admits anything from Docker Hub, unattested.

The cluster must also opt in (`binary_authorization { evaluation_mode =
"PROJECT_SINGLETON_POLICY_ENFORCE" }`). Break-glass deploys are possible with an
annotation and are audit-logged; alert on them.

### Putting it together

```
 user + device ---> IAP (identity, group, access level) ---> LB ---> GKE pod
                                                                 |  (only attested images: Binary Authorization)
                                                                 |  (pod identity: Workload Identity Federation for GKE)
                                                                 v
                                     Cloud Storage / BigQuery inside a VPC-SC perimeter
 CI (GitHub OIDC) ---> Workload Identity Federation (condition: repo + branch) ---> deployer SA
 operator ---> IAP TCP forwarding (35.235.240.0/20 only) ---> node or VM, no public IP
```

Plus, from the earlier lessons inside the cluster: NetworkPolicy (l03) and mesh mTLS with
authorization by principal (l04).

### AWS, briefly

- **Verified Access** is AWS's identity-aware proxy: endpoints (load balancers, network
  interfaces) behind a Verified Access instance with **trust providers** for user identity
  (IAM Identity Center or OIDC) and device posture (third-party MDM/EDR), and policies
  written in Cedar.
- **IAM Roles Anywhere** lets workloads outside AWS (on-premises, other clouds, SPIRE)
  exchange an X.509 certificate from a CA you register (a **trust anchor**) for temporary
  role credentials. The equivalent of Workload Identity Federation for certificate-based
  identity.
- **IRSA** (IAM roles for service accounts) federates the cluster's OIDC issuer with IAM;
  **EKS Pod Identity** (newer) uses an agent on each node and pod identity associations,
  with no per-cluster OIDC provider to manage. Either way, block pods from the node's
  instance metadata (IMDSv2 with a hop limit of 1).
- **Data perimeters** combine service control policies, resource control policies and VPC
  endpoint policies to get what VPC Service Controls give on GCP: "only our identities, on
  our networks, to our resources".

## Try it

No cloud account needed: Terraform plans with a fake token, so nothing can be created. You
need Terraform 1.9+ and network once for the provider download (about 100 MB).

```bash
mkdir -p ~/zt-try && cd ~/zt-try
cat > main.tf <<'EOF'
terraform {
  required_providers {
    google = { source = "hashicorp/google", version = "8.12.0" }
  }
}
provider "google" {
  project      = "example-zt-try"
  access_token = "not-a-real-token" # plans only; apply would fail
}
resource "google_iam_workload_identity_pool" "ci" {
  workload_identity_pool_id = "ci-pool"
}
resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.ci.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  attribute_mapping                  = { "google.subject" = "assertion.sub", "attribute.repository" = "assertion.repository" }
  attribute_condition                = "assertion.repository_owner == \"example-org\""
  oidc { issuer_uri = "https://token.actions.githubusercontent.com" }
}
resource "google_binary_authorization_policy" "p" {
  global_policy_evaluation_mode = "ENABLE"
  default_admission_rule {
    evaluation_mode  = "ALWAYS_ALLOW"
    enforcement_mode = "DRYRUN_AUDIT_LOG_ONLY"
  }
}
EOF
terraform init -input=false >/dev/null && terraform plan -out=try.tfplan -no-color | tail -3
terraform show -json try.tfplan | jq '.planned_values.root_module.resources[] | {type, values: (.values | {attribute_condition, default_admission_rule})}'
```

`Plan: 3 to add`, and the JSON shows exactly what would be created: the provider's
condition, and a Binary Authorization policy that admits everything and only logs. That
second one passes `terraform validate` and any "is Binary Authorization configured?"
check; the plan is where you see it does nothing. Change the rule to
`evaluation_mode = "REQUIRE_ATTESTATION"`, `enforcement_mode = "ENFORCED_BLOCK_AND_AUDIT_LOG"`
and `require_attestations_by = ["projects/example-zt-try/attestors/built-by-ci"]`, and plan
again to see the difference.

**Clean up:** `cd ~ && rm -r ~/zt-try`.

## Common mistakes

- **IAP for `domain:` or `allAuthenticatedUsers`** instead of a group, and no access level.
- **Access levels that are IP ranges**: the VPN, renamed.
- **SSH open to the internet "temporarily"** next to a working IAP TCP forwarding setup.
- **Workload Identity on the cluster, `GCE_METADATA` on a node pool,** and a node service
  account with storage roles: every pod on those nodes reads the bucket.
- **Service account keys kept "for the batch job"**; no org policy blocking new ones.
- **A federation provider with no attribute condition** and grants to the whole pool.
- **VPC-SC perimeters in dry run indefinitely**; nobody reads the dry-run violations.
- **Binary Authorization `ALWAYS_ALLOW` or dry-run, or a broad allowlist pattern.**

## AWS ↔ GCP

The map at the start of Concepts is the side-by-side. The differences that matter in a
review:

- **Data perimeter:** GCP has one product (VPC Service Controls) evaluated on every API
  call to a restricted service; on AWS you assemble it from SCPs, resource control
  policies, resource policies and VPC endpoint policies, and test each path yourself.
- **Image admission:** GKE has Binary Authorization built in; on EKS it's an admission
  controller you install and keep healthy (a failing webhook blocks or, worse, admits).
- **Device posture:** both rely on an endpoint agent or MDM; IAP reads it through access
  levels, Verified Access through third-party device trust providers.
- **Pod identity:** GKE's metadata server intercepts credential requests per node pool
  setting; on EKS you also have to keep pods off the node's instance metadata (IMDSv2 hop
  limit 1) or they get the node role.

## Check yourself

1. What does an access level add to an IAP grant, and why is an IP-only level a smell?
2. A node pool runs `GCE_METADATA` on a cluster with Workload Identity enabled. What can a
   pod on it do?
3. Why does a GitHub OIDC provider need an attribute condition, even if the IAM grant names
   one repository?
4. IAM allows a stolen service account key to read a bucket. What stops the read with VPC
   Service Controls, and what doesn't?
5. Binary Authorization is "enabled" with an allowlist pattern `docker.io/*`. What runs?
6. Give the AWS counterpart of IAP, Workload Identity Federation (X.509), Workload Identity
   Federation for GKE, and VPC Service Controls.

<details>
<summary>Answers</summary>

1. A condition on the request's context: device posture (managed, encrypted, screen lock),
   region, IP. IP-only levels trust network location, which zero trust says grants
   nothing.
2. Read the node's service account token from the metadata server and use every
   permission that service account has, regardless of its own Kubernetes identity.
3. Defence in depth and blast radius: without a condition any GitHub workflow anywhere can
   exchange its token in the pool, so one over-broad grant (now or later, like
   `principalSet://.../*`) trusts the whole of GitHub. The condition rejects foreign tokens
   before IAM is consulted.
4. The perimeter refuses requests to restricted services from outside it (the attacker's
   laptop), whatever IAM says. It doesn't stop reads from inside the perimeter, by an
   identity that has access there (a compromised workload inside); IAM and workload
   controls handle that.
5. Every image from Docker Hub, with no attestation, plus whatever else the rules allow.
6. Verified Access; IAM Roles Anywhere; EKS Pod Identity (or IRSA); data perimeters (SCPs,
   resource control policies, VPC endpoint policies).

</details>

## The challenge

[challenge/README.md](challenge/README.md): a Terraform configuration lifted from the data
centre. Graded on `terraform plan` with a fake token: no account, no cost, nothing
created.

## Further reading

- *Zero Trust Networks*, 2nd ed. (Rais, Morillo, Gilman & Barth, O'Reilly 2024).
- Google Cloud: [IAP overview](https://cloud.google.com/iap/docs/concepts-overview),
  [IAP TCP forwarding](https://cloud.google.com/iap/docs/using-tcp-forwarding),
  [access levels](https://cloud.google.com/access-context-manager/docs/overview),
  [Chrome Enterprise Premium](https://cloud.google.com/beyondcorp-enterprise/docs/overview),
  [Workload Identity Federation for GKE](https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity),
  [Workload Identity Federation](https://cloud.google.com/iam/docs/workload-identity-federation)
  and [with deployment pipelines](https://cloud.google.com/iam/docs/workload-identity-federation-with-deployment-pipelines),
  [VPC Service Controls](https://cloud.google.com/vpc-service-controls/docs/overview),
  [Binary Authorization](https://cloud.google.com/binary-authorization/docs/overview).
- Terraform: [Google provider](https://registry.terraform.io/providers/hashicorp/google/latest/docs).
- AWS: [Verified Access](https://docs.aws.amazon.com/verified-access/latest/ug/what-is-verified-access.html),
  [IAM Roles Anywhere](https://docs.aws.amazon.com/rolesanywhere/latest/userguide/introduction.html),
  [EKS Pod Identity](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html),
  [data perimeters](https://docs.aws.amazon.com/whitepapers/latest/building-a-data-perimeter-on-aws/building-a-data-perimeter-on-aws.html).
- GitHub: [OIDC token claims](https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect).
