# 11 DevSecOps

Supply chain (SBOMs, signing, admission), secrets management, policy as code, scanning in
pipelines, compliance environments. *(Swaraj; Rosso et al.)*

The lessons are written for a platform team on GKE that runs regulated workloads (FedRAMP,
and DoD impact levels IL2, IL4 and IL5), so security is framed the way an assessor sees it:
controls, and evidence that they work. l01 sets up that frame (threat modeling, NIST SP
800-53 controls, evidence, the POA&M); l02 builds the merge gate (scanners, severity,
waivers that expire); l03 proves where an image came from (SBOMs, SLSA provenance, cosign
signatures, verification at admission); l04 hardens the cluster and its workloads (CIS
benchmark, private clusters, nodes, Pod Security `restricted`, tokens, default-deny
networking, audit logs). AWS equivalents appear in each lesson as the mapping, not the
lead. The lessons build on, and don't repeat,
[07 l01-l03](../07-kubernetes-production/) (RBAC, admission policy, secrets),
[08 l03, l05, l06](../08-terraform/) (policy on the plan, quality gates, pipelines),
[10 l01](../10-cicd-gitops/l01-pipeline-design/) (securing CI),
[03 l10](../03-go-devops-tooling/l10-distributing-tools/) (checksums, SBOM pointers) and
[09 l02](../09-managed-kubernetes-cloud/l02-workload-identity/) (workload identity).

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Threat modeling, controls and evidence: STRIDE, the four layers, NIST SP 800-53, FedRAMP and impact levels, the POA&M](l01-threat-modeling-and-controls/) | assessment: map sixteen controls to evidence artifacts, judge each against the SSP, put the gaps on the POA&M, and redo the STRIDE threat model | Python 3, `jq` |
| l02 | [Scanning in pipelines: SAST, SCA, secrets, IaC and image scanning, severity gating, waivers and VEX](l02-scanning-in-pipelines/) | break/fix + build: clean leaked keys out of history, fix the findings, and write a merge gate that fails closed and honours expiring waivers; graded on two dozen hidden repositories | git, `jq`, Trivy, gitleaks |
| l03 | [Supply chain: digests, SBOMs, SLSA provenance, cosign signing (key-based and keyless), Binary Authorization and admission](l03-supply-chain/) | build: a release pinned by digest, signed, with SBOM and SLSA provenance attestations, that an admission check admits while unsigned, forged, by-tag and foreign images are denied | Docker, `jq`, Trivy, cosign (downloaded if missing) |
| l04 | [Hardening clusters and workloads: CIS benchmarks, private clusters, node images, Pod Security restricted, tokens, default deny, audit logs](l04-hardening-clusters-and-workloads/) | break/fix: a namespace switched to Pod Security `restricted`; make four workloads run and work, drop unneeded tokens, and allow only the contracted flows | k3d `practice`, kubectl |

Order: l01 first (it sets up the vocabulary the others use). l02 and l03 in either order;
l03 assumes you have met admission policy in [07/l02](../07-kubernetes-production/l02-admission-and-policy/).
l04 after [06/l06](../06-kubernetes-networking/l06-network-policy/). Drill j2 fits after
l02, and j1 after [07/l03](../07-kubernetes-production/l03-secrets-management/).

## Prerequisites

- [07 Running Kubernetes in production](../07-kubernetes-production/) l01-l03.
- [06 l06 Network policy](../06-kubernetes-networking/l06-network-policy/) before l04.
- Comfort with `jq` and Git history ([00 f03](../00-fundamentals/f03-git/)).

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [j1](drills/j1-secret-in-docker-inspect/) `j1-secret-in-docker-inspect` | Secrets: the password every developer can read | ~35m | Docker + Compose |
| [j2](drills/j2-secret-in-git-history/) `j2-secret-in-git-history` | Git: the key was removed four months ago | ~40m | git, Python 3 |
