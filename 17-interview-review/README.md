# 17 Interview and review

The capstone. It consolidates modules 00-16 and stress-tests them the way a staff-level
interview loop, a design review or a hard on-call week does: under time pressure, with
several things broken at once, and with somebody asking "what happens if". *(Vedmich &
Dovnar)*

Come back to this module before a design review, before an on-call week, and in the two
weeks before starting a new platform role. Retake the l01 exam and an l02 gauntlet each
time; the scores tell you which earlier lessons to reread, and the review map below says
where they are.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Kubernetes deep review: the request path end to end, scheduling edge cases, the packet walk, failure modes and blast radius](l01-kubernetes-deep-review/) | build: a 50-question graded oral exam; scores by topic with the lessons to revisit | Python 3, PyYAML |
| l02 | [Troubleshooting gauntlet: sweep, classify, fix many faults on one clock, keep the guardrails](l02-troubleshooting-gauntlet/) | break/fix, timed: 5 (or more) random faults from a pool of 13, each in its own `m17-*` namespace; elapsed time recorded | k3d, kubectl, Python 3 |
| l03 | [System design for platforms: requirements, SLOs, capacity, failure modes, trade-offs, migration; four worked designs](l03-system-design-for-platforms/) | build: a design doc for a regional image mirror, checked for structure and arithmetic | Python 3, PyYAML |
| l04 | [The first 90 days: reading a platform, the dependency map, on-call gaps, small wins, the first RFC](l04-first-90-days/) | build: a ramp plan for a fictional platform: dependency map and runbook gaps graded exactly, plus a 30/60/90 plan | Python 3, PyYAML |

Order: l01 first (it is the fastest way to find your weak topics), then l02, l03 and l04 in
any order. l02 is worth repeating with new seeds until five faults take under 30 minutes.

## Review map

The must-know concepts from every earlier module, and where to revisit each. If an l01 topic
or an l02 fault class gave you trouble, start from the matching row.

| Module | Must know cold | Revisit |
|---|---|---|
| [00 Fundamentals](../00-fundamentals/) | signals and exit codes (128+N, SIGTERM vs SIGKILL); DNS, TCP and the TLS chain; containers are namespaces plus cgroups; `kubectl apply` is a declarative request that controllers reconcile; the troubleshooting method: workload, then config, then code | [f01](../00-fundamentals/f01-shell-linux/), [f02](../00-fundamentals/f02-networking/), [f07](../00-fundamentals/f07-kubernetes-mental-model/), [f10](../00-fundamentals/f10-troubleshooting-method/) |
| [01 Go core](../01-go-core/) | slices share backing arrays; interfaces are satisfied implicitly, and a nil pointer in an interface isn't a nil interface; errors are values (`errors.Is`/`As`, wrapping with `%w`); table tests, `httptest` and the race detector | [l02](../01-go-core/l02-composite-types/), [l06](../01-go-core/l06-methods-interfaces/), [l08](../01-go-core/l08-errors/), [l12](../01-go-core/l12-testing/) |
| [02 Go concurrency](../02-go-concurrency/) | who closes a channel and who waits; the memory model and when you need a mutex; context cancellation through every call; bounded worker pools and backpressure; finding leaks and races in a running program | [l01](../02-go-concurrency/l01-goroutines-channels/), [l03](../02-go-concurrency/l03-context-cancellation/), [l04](../02-go-concurrency/l04-concurrency-patterns/), [l05](../02-go-concurrency/l05-debugging-concurrency/) |
| [03 Go for DevOps tooling](../03-go-devops-tooling/) | atomic writes; strict decoding of config; HTTP clients with timeouts and retries with jittered backoff; a CLI's exit codes and signal handling; rollouts that stop when health fails | [l01](../03-go-devops-tooling/l01-files-filesystem/), [l04](../03-go-devops-tooling/l04-cli-tools/), [l05](../03-go-devops-tooling/l05-automating-commands/), [l07](../03-go-devops-tooling/l07-designing-for-failure/) |
| [04 Containers](../04-containers/) | the runtime chain (containerd, shim, runc); PID 1 and signal handling; layer caching and multi-stage builds; secrets never in layers; capabilities, seccomp and why the Docker socket is root | [l01](../04-containers/l01-container-internals/), [l02](../04-containers/l02-building-images-well/), [l04](../04-containers/l04-debugging-and-runtime-security/) |
| [05 Kubernetes core](../05-kubernetes-core/) | requests drive scheduling, limits drive throttling and OOM, QoS drives eviction; probes and the Pod lifecycle; the control plane and only the API server touching etcd; watches and resourceVersion; PV, PVC, StorageClass and `WaitForFirstConsumer` | [l02](../05-kubernetes-core/l02-resources-qos/), [l03](../05-kubernetes-core/l03-kubelet-lifecycle/), [l04](../05-kubernetes-core/l04-control-plane/), [l05](../05-kubernetes-core/l05-etcd-watches/), [l06](../05-kubernetes-core/l06-storage/) |
| [06 Kubernetes networking](../06-kubernetes-networking/) | Pod-to-Pod without NAT and what the CNI does; Services, EndpointSlices and kube-proxy DNAT per connection; cluster DNS, search domains and `ndots`; Ingress vs Gateway API; NetworkPolicy default-deny and the DNS egress rule | [l02](../06-kubernetes-networking/l02-cni-pod-networking/), [l03](../06-kubernetes-networking/l03-services-kube-proxy/), [l04](../06-kubernetes-networking/l04-cluster-dns/), [l06](../06-kubernetes-networking/l06-network-policy/), [l08](../06-kubernetes-networking/l08-debugging-network-at-scale/) |
| [07 Running Kubernetes in production](../07-kubernetes-production/) | RBAC scope (Role vs ClusterRole vs bindings) and least privilege; admission order and webhook failure policy; secrets delivery and rotation; HPA, cluster autoscaling and PDBs; upgrades, backup and restore | [l01](../07-kubernetes-production/l01-multi-tenancy-and-rbac/), [l02](../07-kubernetes-production/l02-admission-and-policy/), [l03](../07-kubernetes-production/l03-secrets-management/), [l04](../07-kubernetes-production/l04-autoscaling-and-capacity/), [l05](../07-kubernetes-production/l05-day2-operations/) |
| [08 Terraform](../08-terraform/) | reading a plan (replace vs update in place); state, locking and imports; module interfaces that scale; `moved` blocks for safe refactors; plan, approve, apply pipelines | [l02](../08-terraform/l02-module-design/), [l03](../08-terraform/l03-the-plan/), [l04](../08-terraform/l04-state/), [l06](../08-terraform/l06-delivery-pipelines/), [l07](../08-terraform/l07-testing-refactoring/) |
| [09 Managed Kubernetes and cloud](../09-managed-kubernetes-cloud/) | who runs what on GKE and EKS; workload identity instead of keys; VPC-native networking and container-native load balancing; regional vs zonal clusters, fleets and cost | [l01](../09-managed-kubernetes-cloud/l01-gke-and-eks-architecture/), [l02](../09-managed-kubernetes-cloud/l02-workload-identity/), [l03](../09-managed-kubernetes-cloud/l03-gke-networking-and-lbs/), [l04](../09-managed-kubernetes-cloud/l04-multi-region-and-fleet/) |
| [10 CI/CD and GitOps](../10-cicd-gitops/) | build once, promote the same artifact; GitOps reconciliation, drift and self-heal; sync waves and hooks; canaries with automated analysis and rollback | [l01](../10-cicd-gitops/l01-pipeline-design/), [l02](../10-cicd-gitops/l02-gitops-argocd-fundamentals/), [l03](../10-cicd-gitops/l03-sync-waves-hooks-and-scale/), [l04](../10-cicd-gitops/l04-progressive-delivery/) |
| [11 DevSecOps](../11-devsecops/) | threat models that produce controls and evidence; scanning gates that don't drown teams; SBOMs, provenance, signing and verification at admission; Pod Security and node hardening | [l01](../11-devsecops/l01-threat-modeling-and-controls/), [l03](../11-devsecops/l03-supply-chain/), [l04](../11-devsecops/l04-hardening-clusters-and-workloads/) |
| [12 Observability and incidents](../12-observability/) | the four golden signals and PromQL rates; SLOs, error budgets and burn-rate alerts; traces and correlation IDs; incident roles, mitigation first, blameless postmortems | [l01](../12-observability/l01-metrics-and-prometheus/), [l02](../12-observability/l02-alerting-and-slos/), [l03](../12-observability/l03-logs-and-traces/), [l04](../12-observability/l04-incident-response/) |
| [13 Extending Kubernetes](../13-extending-kubernetes/) | groups, versions, kinds and resources; informers, caches and work queues; level-triggered, idempotent reconciliation; CRD schema validation and status; finalizers and owner references | [l01](../13-extending-kubernetes/l01-api-machinery/), [l02](../13-extending-kubernetes/l02-client-go-informers/), [l03](../13-extending-kubernetes/l03-crds-and-validation/), [l04](../13-extending-kubernetes/l04-operators-controller-runtime/) |
| [14 Services in Go](../14-services-in-go/) | middleware chains and request context; a configured `http.Server` with timeouts and TLS; least-privilege database access; health endpoints, probes and graceful shutdown; small non-root images | [l07](../14-services-in-go/l07-middleware/), [l10](../14-services-in-go/l10-https-server/), [l16](../14-services-in-go/l16-container-image/), [l19](../14-services-in-go/l19-probes-shutdown/) |
| [15 Platform engineering](../15-platform-engineering/) | platform as a product with users and a roadmap from evidence; golden paths and the platform API; DORA and honest measurement; spotting anti-patterns and deciding which debt to pay | [l01](../15-platform-engineering/l01-platform-as-a-product/), [l02](../15-platform-engineering/l02-platform-architecture-and-control-planes/), [l03](../15-platform-engineering/l03-measuring-platforms/), [l04](../15-platform-engineering/l04-anti-patterns-and-tech-debt/) |
| [16 AI-assisted engineering](../16-ai-assisted-engineering/) | a model is an unreliable network dependency: retries, timeouts, validation; agent loops with budgets and traces; tool servers with read-only defaults; guardrails against injection, exfiltration and excessive agency | [l01](../16-ai-assisted-engineering/l01-llm-fundamentals-for-engineers/), [l02](../16-ai-assisted-engineering/l02-building-an-agent-loop/), [l03](../16-ai-assisted-engineering/l03-mcp-and-tool-servers/), [l04](../16-ai-assisted-engineering/l04-guardrails-and-safe-agentic-workflows/) |

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

The `system-design` folder is a Staff-level design track graded by a rubric and mock rounds, not by `verify.sh`.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [e1](drills/e1-disk-full-phantom/) `e1-disk-full-phantom` | Linux: disk is full but nothing is using the space *(planned: spec only)* | ~30m | see Setup |
| [e2](drills/e2-postgres-connections/) `e2-postgres-connections` | Postgres: FATAL too many clients, and who is to blame *(planned: spec only)* | ~35m | see Setup |
| [e3](drills/e3-layered-latency/) `e3-layered-latency` | Diagnose 'the site is slow' across four layers *(planned: spec only)* | ~45m | see Setup |
| [system-design](drills/system-design/) | Staff-level system design: 13 prompts, rubric, mock rounds | 13 × ~1h | paper, a partner |

## Prerequisites

Everything before it. In particular: [00/f10](../00-fundamentals/f10-troubleshooting-method/)
(the method l02 drills), modules [05](../05-kubernetes-core/), [06](../06-kubernetes-networking/)
and [07](../07-kubernetes-production/) (l01 and l02), [12](../12-observability/) (SLOs and
incidents, l03 and l04) and [15](../15-platform-engineering/) (l03 and l04).
