# 19 PKI, TLS and secrets

Certificate authorities and chains, debugging TLS, mutual TLS and workload identity,
cert-manager, secret stores with per-tenant identity, and the day-2 work of expiry
monitoring, rotation and leak response. GCP first (Certificate Authority Service,
Certificate Manager, Secret Manager, Workload Identity Federation, Cloud KMS), with AWS
equivalents in each lesson. *(Soto Bueno & Block; Rosso et al.; Strong & Lancey;
Domingus & Arundel)*

The lessons build on, and don't repeat,
[f02](../00-fundamentals/f02-networking/) (the TLS handshake, chains, SANs, issuing a
leaf with `openssl`), [06/l05](../06-kubernetes-networking/l05-ingress-gateway-api/)
(TLS on Ingress and Gateway), [07/l03](../07-kubernetes-production/l03-secrets-management/)
(what a Secret protects, leak paths, encryption at rest, delivery patterns) and
[09/l02](../09-managed-kubernetes-cloud/l02-workload-identity/) (workload identity).

l01-l03 run locally with OpenSSL (and Python for l03; Docker for one case in l02), on
`127.0.0.1` ports 19101-19406. l04 and l05 install cluster-wide operators
(cert-manager, External Secrets Operator), so they run on their own k3d cluster,
`course-m19` (context `k3d-course-m19`; API on `127.0.0.1:19440`, ingress on
`127.0.0.1:19443`), created by their `setup.sh` and deleted by `teardown.sh` once neither
lesson's namespaces remain. Nothing in this module touches the `practice` cluster.
[lib-m19/course-m19.sh](lib-m19/course-m19.sh) `up|status|down` manages it by hand for the
"Try it" sections. Every download is pinned by version and SHA-256.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [PKI from the ground up: CAs, chains, constraints, key usage, lifetimes, revocation](l01-pki-fundamentals/) | build: a two-tier PKI to a written contract, proven with a mutual-TLS handshake | OpenSSL 3 |
| l02 | [Debugging TLS: reading s_client, chains, names, clocks, trust stores in images](l02-debugging-tls/) | break/fix: six services, six TLS failures, one inside a container image | OpenSSL 3, curl, Docker |
| l03 | [Mutual TLS and workload identity: who verifies whom, SPIFFE IDs, meshes](l03-mtls/) | break/fix: lock a service to one workload identity, and stop its caller trusting impostors | Python 3, OpenSSL 3, curl |
| l04 | [cert-manager: issuers, Certificates, Ingress, renewal, trust distribution](l04-cert-manager/) | break/fix: certificates that never issued, untrusted clients, and a live renewal | k3d `course-m19`, kubectl, jq, curl |
| l05 | [Secrets: stores, identity and delivery (Secret Manager, Workload Identity, ESO, CSI, KMS)](l05-secrets-delivery/) | break/fix: per-tenant identities and stores, no in-namespace leak, a rotation that reaches the pod | k3d `course-m19`, kubectl, Helm, jq |
| l06 | [Operating PKI and secrets: expiry monitoring, rotation runbooks, leak response, design review](l06-operating-pki-and-secrets/) | build: certificate alert rules graded by hidden unit tests | promtool (downloaded if missing) |

Order: l01 → l02 → l03 in sequence; l04 after l01; l05 after
[07/l03](../07-kubernetes-production/l03-secrets-management/) and
[09/l02](../09-managed-kubernetes-cloud/l02-workload-identity/); l06 last (it uses
[12/l02](../12-observability/l02-alerting-and-slos/)'s alerting rules). Related drills:
[06 i1](../06-kubernetes-networking/drills/i1-tls-missing-intermediate/) after l02,
[06 i4](../06-kubernetes-networking/drills/i4-mtls-after-ca-rotation/) after l03,
[11 j1](../11-devsecops/drills/j1-secret-in-docker-inspect/) and
[j2](../11-devsecops/drills/j2-secret-in-git-history/) with l05 and l06.

## Prerequisites

- [f02 Networking](../00-fundamentals/f02-networking/) (TLS section).
- [07 l01-l03](../07-kubernetes-production/) (RBAC, admission, secrets) before l04-l05.
- [12 l02](../12-observability/l02-alerting-and-slos/) (alerting rules, `promtool test
  rules`) before l06.
- For l04 and l05: Docker, k3d and about 2 GB of free memory for the `course-m19` cluster.
