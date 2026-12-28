# 24 Zero trust

The model (NIST SP 800-207 and 800-207A), workload identity with SPIFFE and SPIRE,
segmentation with NetworkPolicy, identity-based service authorization with a service mesh
and admission policy, identity-aware access for people and devices, and the managed
controls on GCP (IAP, access levels, Workload Identity Federation, VPC Service Controls,
Binary Authorization) with their AWS equivalents. _(Rais, Morillo, Gilman & Barth)_

Zero trust isn't a product; it's a set of decisions about where trust comes from. This
module builds the layers in order: the vocabulary and the policy decision (l01), the
identities workloads carry (l02), the network tier underneath (l03), the identity tier on
top (l04), the same ideas for people (l05), and the cloud services that implement them
(l06). It links to, and doesn't repeat,
[19/l03](../19-pki-tls-secrets/l03-mtls/) (mTLS mechanics),
[06/l06](../06-kubernetes-networking/l06-network-policy/) (NetworkPolicy mechanics),
[07/l02](../07-kubernetes-production/l02-admission-and-policy/) (admission control),
[09/l02](../09-managed-kubernetes-cloud/l02-workload-identity/) (workload identity on GKE
and EKS), [11](../11-devsecops/) (controls, supply chain, hardening) and
[18](../18-gcp-foundations/) (GCP IAM and networking).

Where things run:

- **l01** needs only Python 3.11+.
- **l03** and **l05** run on the k3d `practice` cluster in their own `m24-*` namespaces,
  using only namespaced objects (NetworkPolicies, Deployments).
- **l02** and **l04** install cluster-wide components (SPIRE; Istio and an admission
  policy), so they run on a throwaway k3d cluster, `course-zt` (context `k3d-course-zt`,
  one server node, API on `127.0.0.1:24440` only, no other ports published), created by
  their `setup.sh` and deleted by `teardown.sh` once neither lesson's namespaces remain.
  [lib-zt/course-zt.sh](lib-zt/course-zt.sh) `up|status|down` manages it by hand for the
  "Try it" sections. Nothing in this module installs anything cluster-wide on `practice`.
- **l06** is validate-only: Terraform plans against the Google provider with a fake access
  token. No cloud account, no cost, nothing is ever applied.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [The zero-trust model: tenets, PE/PA/PEP, trust algorithms, why the perimeter fails](l01-zero-trust-model/) | build: rewrite a VPN-era access policy for a small policy decision point; 2,520 requests graded, none may depend on network location | Python 3.11+ |
| l02 | [Workload identity: SPIFFE IDs, SVIDs, SPIRE attestation and registration](l02-workload-identity/) | break/fix: a debug pod holds the payments identity, orders has none, an entry points at a dead cluster, SVIDs live a day | k3d `course-zt`, kubectl, Python 3 |
| l03 | [The network tier: default-deny segmentation, and why labels aren't identity](l03-network-policy/) | break/fix: the frontend can't reach the api, a look-alike pod in another namespace can, and egress is wide open | k3d `practice`, kubectl |
| l04 | [The identity tier: Istio mTLS, authorization by principal, admission guardrails](l04-mesh-authorization/) | break/fix: money moves with a header from outside the mesh, web reads balances, pods can leave the mesh | k3d `course-zt`, kubectl |
| l05 | [Users and devices: BeyondCorp, identity-aware proxies, short-lived sessions, SASE/ZTNA](l05-users-and-devices/) | break/fix: oauth2-proxy and Dex in front of a wiki; a partner account, a health-check bypass, a way around the proxy, 30-day sessions | k3d `practice`, kubectl, jq |
| l06 | [Zero trust on the cloud: IAP, access levels, Workload Identity Federation, VPC-SC, Binary Authorization; AWS equivalents](l06-cloud-zero-trust/) | break/fix to a contract on a Terraform plan (validate-only, fake token): every finding from a zero-trust review across people, workloads, CI and images | Terraform 1.9+ (pinned download if missing), Python 3 |

Order: l01 first; l02 → l03 → l04 in sequence (l04 contrasts with l03 and uses l02's
identities); l05 any time after l01; l06 last.

## Prerequisites

- [19/l03](../19-pki-tls-secrets/l03-mtls/) (mutual TLS) before l02 and l04.
- [06/l06](../06-kubernetes-networking/l06-network-policy/) before l03.
- [07/l02](../07-kubernetes-production/l02-admission-and-policy/) before l04.
- [09/l02](../09-managed-kubernetes-cloud/l02-workload-identity/) and
  [18/l01](../18-gcp-foundations/l01-hierarchy-and-iam/) and [l03](../18-gcp-foundations/l03-networking/)
  before l06.
- For l02 and l04: Docker, k3d and about 2.5 GB of free memory for `course-zt`.

## Tool versions

Everything is pinned; tested with:

| Component | Version | Where |
|---|---|---|
| k3s (both clusters) | v1.35.5+k3s1 (`rancher/k3s:v1.35.5-k3s1`) | k3d 5.9 |
| kubectl | 1.37 | |
| SPIRE server and agent | 1.17.0 (`ghcr.io/spiffe/spire-server`, `spire-agent`) | l02 |
| Istio (istioctl, istiod, proxy) | 1.32.2, minimal profile, sidecar mode; istioctl downloaded and checked by SHA-256 into `lib-zt/.cache/` | l04 |
| Dex | v2.46.1 (`ghcr.io/dexidp/dex`) | l05 |
| oauth2-proxy | v7.15.6 (`quay.io/oauth2-proxy/oauth2-proxy`) | l05 |
| busybox | 1.36.1 | l03, l04 |
| Python image | `python:3.12-alpine` | l04, l05 |
| Terraform | 1.17.2 (pinned download if not on PATH; 1.9+ works) | l06 |
| Google provider | 8.12.0 | l06 |

k3s enforces NetworkPolicy with its embedded kube-router policy controller (on unless the
server runs with `--disable-network-policy`); l03 and l05 rely on it.
