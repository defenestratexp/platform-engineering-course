# 15 Platform engineering

Internal developer platforms, golden paths, platform as a product, anti-patterns.
*(Oliver et al.; Korbacher et al.; Bachlmayr et al.)*

The lessons are about reasoning like a platform architect: deciding what to build from
evidence, designing the interface developers write against, measuring whether any of it
worked, and reviewing an existing platform honestly. They are written for a large estate
(hundreds of microservices on GKE, under FedRAMP) but the ideas hold at any size. The
drills that follow are the build side: the SDKs, CLIs, libraries and templates a platform
team ships.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Platform as a product: IDPs, Team Topologies, cognitive load, thinnest viable platform, golden paths vs guardrails vs gates, roadmaps, maturity](l01-platform-as-a-product/) | build: a prioritised roadmap and paved-road proposal from tickets, incidents, a survey and the service catalog, every claim checked against the data | Python 3 |
| l02 | [Platform architecture and control planes: layers, Kubernetes as a control plane, CRDs, Crossplane, KRO, catalogs, tenancy, API versioning](l02-platform-architecture-and-control-planes/) | build: a `WebService` platform API (CRD with a field budget) and a renderer that turns it into policy-compliant Deployment, Service, HPA, PDB and NetworkPolicy | k3d `practice`, kubectl, Python 3 (or Go 1.25+) |
| l03 | [Measuring platforms: DORA, SPACE, DevEx, surveys, adoption, cost, toil, Goodhart's law](l03-measuring-platforms/) | build: a DORA calculator from deploy, commit and incident events, graded on eight event sets full of edge cases | Python 3 (or Go 1.25+) |
| l04 | [Anti-patterns and technical debt: reviewing a platform, choosing debt, FinOps, strangler fig](l04-anti-patterns-and-tech-debt/) | build: an architecture review with evidence pointers and a per-team capacity-waste analysis, graded against hashed answers | Python 3 |

Order: l01 to l04. l02 is the only one that needs a cluster. None of the lessons repeats
a drill: l01 prioritises (p7 builds a golden-path template), l02 designs the runtime API
(p1-p3 version an HTTP API and its SDK), l03 measures delivery (p8 measures adoption).

## Prerequisites

- [07/l01](../07-kubernetes-production/l01-multi-tenancy-and-rbac/) and
  [07/l02](../07-kubernetes-production/l02-admission-and-policy/): tenancy, RBAC and
  admission, which l02 builds on.
- [10 CI/CD and GitOps](../10-cicd-gitops/): Argo CD and ApplicationSets, the delivery path
  the l02 renderer would run in.
- [11/l01](../11-devsecops/l01-threat-modeling-and-controls/): controls, which l01's gates
  and l04's findings refer to.
- [12/l02](../12-observability/l02-alerting-and-slos/): SLOs, used in l01 and l03.
- [13/l03](../13-extending-kubernetes/l03-crds-and-validation/) and
  [13/l04](../13-extending-kubernetes/l04-operators-controller-runtime/): CRD design and
  operators; l02 is the architecture view of the same tools, and deliberately does not
  build another operator.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

Build exercises: tooling other teams depend on. See the [drills index](drills/README.md) for order, where your code goes, and prerequisites.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [p1](drills/p1-api-breaking-changes/) `p1-api-breaking-changes` | Platform SDK: is this API change breaking? | ~60m | Python 3 |
| [p2](drills/p2-go-sdk-client/) `p2-go-sdk-client` | Platform SDK: a Go client library for the deploy API | ~3h | Go 1.26+ |
| [p3](drills/p3-sdk-release/) `p3-sdk-release` | Platform SDK: release it like other teams depend on it | ~2h | Go 1.26+, git |
| [p4](drills/p4-toolenv-cli/) `p4-toolenv-cli` | Platform SDK: one launcher, every team's pinned tools | ~3h | Docker, Python 3 |
| [p5](drills/p5-jenkins-lib-release/) `p5-jenkins-lib-release` | Platform SDK: version the Jenkins shared library and deprecate a flag | ~2.5h | Docker, git, make |
| [p6](drills/p6-tf-module-policy/) `p6-tf-module-policy` | Platform SDK: a policy gate for the Terraform module library | ~1.5h | Python 3 |
| [p7](drills/p7-golden-path-template/) `p7-golden-path-template` | Platform SDK: a golden-path template for new services | ~2h | Go 1.26+, Python 3, make, curl |
| [p8](drills/p8-adoption-report/) `p8-adoption-report` | Platform SDK: who actually uses the platform? | ~50m | Python 3 |
