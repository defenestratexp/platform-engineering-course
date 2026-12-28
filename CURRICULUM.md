# Curriculum

Modules are in study order. **★ = Week-1 track**: do these first if you have limited time
before starting on a platform team. Lessons are added as they're written; a module with no
lessons yet lists what it will cover.

Status: ✅ written and verified · 🚧 in progress · 📋 planned

**Drills** are break/fix and build-to-spec exercises in each module's `drills/` folder, listed
with their budgets in the module README. *Italic* ids are planned (spec only, `verify.sh` exits 2).

## 00 Fundamentals ★

The floor. Short lessons, each with a small challenge, so nothing later leaves you guessing.

| # | Lesson | Status |
|---|---|---|
| f01 | Shell and Linux essentials: processes, signals, exit codes, permissions, pipes | ✅ |
| f02 | Networking essentials: IP and CIDR, ports, DNS, TCP, HTTP, TLS | ✅ |
| f03 | Git for daily work: branches, rebase, bisect, recovering mistakes | ✅ |
| f04 | Containers: images, layers, namespaces, cgroups, what "running" means | ✅ |
| f05 | Go toolchain: modules, build, test, fmt, vet, reading `go doc` | ✅ |
| f06 | Data formats: YAML, JSON, jq and yq, and the mistakes that bite | ✅ |
| f07 | Kubernetes mental model: objects, controllers, reconciliation, and `kubectl apply` end to end | ✅ |
| f08 | Terraform mental model: config, state, plan, apply, and where secrets end up | ✅ |
| f09 | Cloud identity: principals, roles, bindings; AWS and GCP side by side; workload identity | ✅ |
| f10 | The troubleshooting method: running workload first (get, describe, logs, events), then config, then code | ✅ |

**Drills** ([00-fundamentals/drills](00-fundamentals/README.md#drills)): r1, r2, r3, r4, r5, r6, r7, r8, e4, e5, e6, e7, e8, e9, e10, e11 (git r1-r8 go with f03, Linux internals e4-e11 with f01/f02/f04)

## 01 Go core ★

Types, composite types, functions, pointers, methods and interfaces, generics, errors, modules,
the standard library, testing. *(Bodner; Yadav)*

| # | Lesson | Status |
|---|---|---|
| l01 | [Types and declarations](01-go-core/l01-types-declarations/) | ✅ |
| l02 | [Composite types: arrays, slices, maps, structs](01-go-core/l02-composite-types/) | ✅ |
| l03 | [Control flow: blocks, shadowing, `if`, `for`, `switch`](01-go-core/l03-control-flow/) | ✅ |
| l04 | [Functions: multiple returns, closures, `defer`, call by value](01-go-core/l04-functions/) | ✅ |
| l05 | [Pointers: when to use them, nil, and what they cost](01-go-core/l05-pointers/) | ✅ |
| l06 | [Methods and interfaces](01-go-core/l06-methods-interfaces/) | ✅ |
| l07 | [Generics: type parameters and constraints](01-go-core/l07-generics/) | ✅ |
| l08 | [Errors: values, wrapping, `errors.Is`/`As`, and panics](01-go-core/l08-errors/) | ✅ |
| l09 | [Modules and packages: versions, layout, workspaces, private code](01-go-core/l09-modules-packages/) | ✅ |
| l10 | [Go tooling: build metadata, linters, vulnerability checks, reproducible builds](01-go-core/l10-go-tooling/) | ✅ |
| l11 | [The standard library for ops: io, files, time, JSON, HTTP, slog](01-go-core/l11-stdlib-for-ops/) | ✅ |
| l12 | [Testing: tables, fakes, httptest, race, coverage, fuzzing, benchmarks](01-go-core/l12-testing/) | ✅ |
| l13 | [Reflection, `unsafe` and cgo: what they're for, and why ops tools avoid them](01-go-core/l13-reflect-unsafe-cgo/) | ✅ |

## 02 Go concurrency ★

Goroutines, channels, select, sync and atomics, context and cancellation, patterns (pipelines,
fan-out/fan-in, worker pools, rate limiting), races and leaks. *(Cox-Buday; Bodner)*

| # | Lesson | Status |
|---|---|---|
| l01 | [Goroutines and channels: blocking, closing, `select`, and who waits for whom](02-go-concurrency/l01-goroutines-channels/) | ✅ |
| l02 | [`sync` and the memory model: sharing memory without corrupting it](02-go-concurrency/l02-sync-and-memory-model/) | ✅ |
| l03 | [Context and cancellation: stopping work on purpose](02-go-concurrency/l03-context-cancellation/) | ✅ |
| l04 | [Concurrency patterns: pipelines, pools, limits and backpressure](02-go-concurrency/l04-concurrency-patterns/) | ✅ |
| l05 | [Debugging concurrency: races, leaks and deadlocks in a running program](02-go-concurrency/l05-debugging-concurrency/) | ✅ |
| l06 | [Concurrency at scale: confinement, errors, heartbeats, hedging, limits and healing](02-go-concurrency/l06-concurrency-at-scale/) | ✅ |

## 03 Go for DevOps tooling ★

CLIs (flags, cobra, config, output formats), files and processes, HTTP clients, calling cloud
and Kubernetes APIs, packaging and releasing tools. *(Gerardi; Doak & Justice; Polat)*
**Drills** ([03-go-devops-tooling/drills](03-go-devops-tooling/README.md#drills)): s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11, s12, s13

| # | Lesson | Status |
|---|---|---|
| l01 | [Files and filesystems: `os`, `io/fs`, walking trees, atomic writes, `embed`](03-go-devops-tooling/l01-files-filesystem/) | ✅ |
| l02 | [Data formats: streaming JSON, YAML (and which YAML), CSV, strict decoding](03-go-devops-tooling/l02-data-formats/) | ✅ |
| l03 | [Remote data: REST clients done right, `database/sql`, and a first look at gRPC](03-go-devops-tooling/l03-remote-data/) | ✅ |
| l04 | [CLI tools: flags, subcommands, config precedence, output, signals, tests](03-go-devops-tooling/l04-cli-tools/) | ✅ |
| l05 | [Automating commands: `os/exec`, SSH, and rollouts that stop in time](03-go-devops-tooling/l05-automating-commands/) | ✅ |
| l06 | [Calling cloud APIs from Go: AWS and Google Cloud side by side](03-go-devops-tooling/l06-cloud-apis/) | ✅ |
| l07 | [Designing for failure: backoff, rate limits, breakers, and a big red button](03-go-devops-tooling/l07-designing-for-failure/) | ✅ |
| l08 | [OpenTelemetry in Go: traces, metrics, and context that crosses the wire](03-go-devops-tooling/l08-opentelemetry/) | ✅ |
| l09 | [CLI performance: benchmarks, profiles, allocations and many files at once](03-go-devops-tooling/l09-cli-performance/) | ✅ |
| l10 | [Distributing tools: versions, cross-compiling, build tags, reproducible releases](03-go-devops-tooling/l10-distributing-tools/) | ✅ |

## 04 Containers

Image building, multi-stage and minimal images, registries, scanning, runtime security,
Compose for local stacks. *(Schenker)*
**Drills** ([04-containers/drills](04-containers/README.md#drills)): a1, *a2*, *a3*, *a4*, *a5*, *a6*

| # | Lesson | Status |
|---|---|---|
| l01 | [Container internals: the runtime chain, namespaces, cgroups v2, overlayfs, PID 1](04-containers/l01-container-internals/) | ✅ |
| l02 | [Building images well: BuildKit, caching, secrets, minimal bases, multi-platform](04-containers/l02-building-images-well/) | ✅ |
| l03 | [Networking and storage: bridges, DNS, published ports, volumes, mounts and UIDs](04-containers/l03-networking-and-storage/) | ✅ |
| l04 | [Debugging and runtime security: tools-free images, capabilities, seccomp, the socket](04-containers/l04-debugging-and-runtime-security/) | ✅ |

## 05 Kubernetes core ★

Architecture and the control plane, the API and etcd, scheduling, the kubelet and pod
lifecycle, workloads, configuration, storage. *(Love & Vyas; Kubernetes Cookbook; Levan)*
**Drills** ([05-kubernetes-core/drills](05-kubernetes-core/README.md#drills)): b1, b2, b3, b4, b7, b8, b9, b12, b13, b14

| # | Lesson | Status |
|---|---|---|
| l01 | [Pods from first principles](05-kubernetes-core/l01-pods-first-principles/) | ✅ |
| l02 | [Resources, cgroups, QoS and eviction](05-kubernetes-core/l02-resources-qos/) | ✅ |
| l03 | [The kubelet and the pod lifecycle](05-kubernetes-core/l03-kubelet-lifecycle/) | ✅ |
| l04 | [The control plane: API server, scheduler, controllers](05-kubernetes-core/l04-control-plane/) | ✅ |
| l05 | [etcd, resourceVersion and watches](05-kubernetes-core/l05-etcd-watches/) | ✅ |
| l06 | [Storage: volumes, claims, classes and CSI](05-kubernetes-core/l06-storage/) | ✅ |
| l07 | [Workload controllers](05-kubernetes-core/l07-workload-controllers/) | ✅ |
| l08 | [Configuration and packaging: ConfigMaps, Secrets, Helm, Kustomize](05-kubernetes-core/l08-config-packaging/) | ✅ |

## 06 Kubernetes networking ★

CNI, Services and kube-proxy, DNS (including ndots), Ingress and Gateway API, NetworkPolicy,
service mesh basics. *(Strong & Lancey)*
**Drills** ([06-kubernetes-networking/drills](06-kubernetes-networking/README.md#drills)): i1, *i2*, i3, i4, k1, k2

| # | Lesson | Status |
|---|---|---|
| l01 | [Linux networking under containers](06-kubernetes-networking/l01-linux-networking/) | ✅ |
| l02 | [CNI and pod networking](06-kubernetes-networking/l02-cni-pod-networking/) | ✅ |
| l03 | [Services, kube-proxy and EndpointSlices](06-kubernetes-networking/l03-services-kube-proxy/) | ✅ |
| l04 | [Cluster DNS](06-kubernetes-networking/l04-cluster-dns/) | ✅ |
| l05 | [Ingress, Gateway API and service mesh](06-kubernetes-networking/l05-ingress-gateway-api/) | ✅ |
| l06 | [NetworkPolicy](06-kubernetes-networking/l06-network-policy/) | ✅ |
| l07 | [Cloud networking for Kubernetes](06-kubernetes-networking/l07-cloud-networking/) | ✅ |
| l08 | [Debugging network incidents at scale](06-kubernetes-networking/l08-debugging-network-at-scale/) | ✅ |

## 07 Running Kubernetes in production ★

Multi-tenancy, RBAC, admission control, Pod Security, secrets, autoscaling, upgrades,
Helm. *(Rosso, Lander & Brand; Domingus & Arundel)*
**Drills** ([07-kubernetes-production/drills](07-kubernetes-production/README.md#drills)): b5, b6, b10, b11

| # | Lesson | Status |
|---|---|---|
| l01 | [Multi-tenancy and RBAC](07-kubernetes-production/l01-multi-tenancy-and-rbac/) | ✅ |
| l02 | [Admission control and policy](07-kubernetes-production/l02-admission-and-policy/) | ✅ |
| l03 | [Secrets management](07-kubernetes-production/l03-secrets-management/) | ✅ |
| l04 | [Autoscaling and capacity](07-kubernetes-production/l04-autoscaling-and-capacity/) | ✅ |
| l05 | [Day-2 operations: audit, backup, restore and upgrades](07-kubernetes-production/l05-day2-operations/) | ✅ |

## 08 Terraform ★

Language, state and backends, modules and module design, refactoring (`moved`, `import`),
testing, secrets and sensitive values, pipelines. *(Hafner)*
**Drills** ([08-terraform/drills](08-terraform/README.md#drills)): c1, c2, c3, c4, c5, c6, c7, c8, c9, c10

| # | Lesson | Status |
|---|---|---|
| l01 | [The HCL language: types, expressions, iteration](08-terraform/l01-hcl-language/) | ✅ |
| l02 | [Module design that scales](08-terraform/l02-module-design/) | ✅ |
| l03 | [Reading and controlling the plan](08-terraform/l03-the-plan/) | ✅ |
| l04 | [State: backends, locking, imports and surgery](08-terraform/l04-state/) | ✅ |
| l05 | [Quality gates: fmt, validate, lint, scan and policy on the plan](08-terraform/l05-quality-gates/) | ✅ |
| l06 | [Delivery pipelines: plan, approve, apply, promote](08-terraform/l06-delivery-pipelines/) | ✅ |
| l07 | [Testing and refactoring: `terraform test`, mocks, and changing addresses safely](08-terraform/l07-testing-refactoring/) | ✅ |
| l08 | [Providers in depth: aliases, multi-region composition, and what's underneath](08-terraform/l08-advanced-providers/) | ✅ |
| l09 | [Ansible for Kubernetes: configuration management next to Terraform and GitOps](08-terraform/l09-ansible-for-kubernetes/) | ✅ |

## 09 Managed Kubernetes and cloud ★

EKS and GKE side by side: cluster networking, node groups and pools, IRSA and Workload
Identity, load balancers, multi-region design. ☁ labs, Terraform-built.
*(Orr; Shrivastava et al.)*
**Drills** ([09-managed-kubernetes-cloud/drills](09-managed-kubernetes-cloud/README.md#drills)): *h1*, *h2*, *h3*

| # | Lesson | Status |
|---|---|---|
| l01 | [GKE and EKS architecture: who runs what, and how clusters change](09-managed-kubernetes-cloud/l01-gke-and-eks-architecture/) | ✅ |
| l02 | [Workload identity on GKE and EKS](09-managed-kubernetes-cloud/l02-workload-identity/) | ✅ |
| l03 | [GKE networking and load balancers in practice](09-managed-kubernetes-cloud/l03-gke-networking-and-lbs/) | ✅ |
| l04 | [Multi-region clusters, fleets and cost](09-managed-kubernetes-cloud/l04-multi-region-and-fleet/) | ✅ |
| l05 | [EKS in depth: what GKE hides and EKS hands you](09-managed-kubernetes-cloud/l05-eks-in-depth/) | ✅ |
| l06 | [Cloud architecture trade-offs: frameworks, landing zones, topology, data and DR](09-managed-kubernetes-cloud/l06-cloud-architecture-tradeoffs/) | ✅ |

## 10 CI/CD and GitOps

Pipelines, Argo CD, progressive delivery, promotion between environments.
*(Domingus & Arundel; Berton)*
**Drills** ([10-cicd-gitops/drills](10-cicd-gitops/README.md#drills)): g1, g2, *g3*

| # | Lesson | Status |
|---|---|---|
| l01 | [Pipeline design: stages, gates, artifacts and supply chain](10-cicd-gitops/l01-pipeline-design/) | ✅ |
| l02 | [GitOps and Argo CD fundamentals](10-cicd-gitops/l02-gitops-argocd-fundamentals/) | ✅ |
| l03 | [Sync waves, hooks and Argo CD at scale](10-cicd-gitops/l03-sync-waves-hooks-and-scale/) | ✅ |
| l04 | [Progressive delivery with Argo Rollouts](10-cicd-gitops/l04-progressive-delivery/) | ✅ |

## 11 DevSecOps

Supply chain (SBOMs, signing, admission), secrets management, policy as code, scanning in
pipelines, compliance environments. *(Swaraj; Rosso et al.)*
**Drills** ([11-devsecops/drills](11-devsecops/README.md#drills)): j1, j2

| # | Lesson | Status |
|---|---|---|
| l01 | [Threat modeling, controls and evidence](11-devsecops/l01-threat-modeling-and-controls/) | ✅ |
| l02 | [Scanning in pipelines](11-devsecops/l02-scanning-in-pipelines/) | ✅ |
| l03 | [Supply chain: SBOMs, provenance, signing and admission](11-devsecops/l03-supply-chain/) | ✅ |
| l04 | [Hardening clusters and workloads](11-devsecops/l04-hardening-clusters-and-workloads/) | ✅ |

## 12 Observability and incidents

Metrics, logs, traces, Prometheus and alerting, SLOs, incident response and postmortems.
*(Domingus & Arundel; Cade)*
**Drills** ([12-observability/drills](12-observability/README.md#drills)): *d1*, *d2*, *d3*

| # | Lesson | Status |
|---|---|---|
| l01 | [Metrics and Prometheus: what to measure, how it is collected, how to ask it questions](12-observability/l01-metrics-and-prometheus/) | ✅ |
| l02 | [Alerting and SLOs: page on what users feel, and only when it matters](12-observability/l02-alerting-and-slos/) | ✅ |
| l03 | [Logs and traces: following one request through many services](12-observability/l03-logs-and-traces/) | ✅ |
| l04 | [Incident response: stop the bleeding, then fix it, then learn from it](12-observability/l04-incident-response/) | ✅ |

## 13 Extending Kubernetes with Go

client-go, informers and work queues, CRDs, controllers and operators. *(Hausenblas &
Schimanski)*

| # | Lesson | Status |
|---|---|---|
| l01 | [API machinery: groups, versions, kinds, resources, and the rules every client follows](13-extending-kubernetes/l01-api-machinery/) | ✅ |
| l02 | [client-go: informers, work queues and the controller loop](13-extending-kubernetes/l02-client-go-informers/) | ✅ |
| l03 | [CustomResourceDefinitions: designing and validating a platform API](13-extending-kubernetes/l03-crds-and-validation/) | ✅ |
| l04 | [Operators with controller-runtime](13-extending-kubernetes/l04-operators-controller-runtime/) | ✅ |

## 14 Services in Go

REST APIs, gRPC, microservice patterns, event-driven design, serverless.
*(Espino; Babal; Shuiskov; Stack; Labouardy)* · ported: the notebin web-app build track (inspired by Let's Go)

| # | Lesson | Status |
|---|---|---|
| l01 | [A module, a server and a router](14-services-in-go/l01-routing/) | ✅ |
| l02 | [Project layout, HTML templates and static files](14-services-in-go/l02-templates-static/) | ✅ |
| l03 | [Configuration, structured logging and error handling](14-services-in-go/l03-config-logging/) | ✅ |
| l04 | [A database and a least-privilege account](14-services-in-go/l04-mysql-setup/) | ✅ |
| l05 | [A connection pool and a data model](14-services-in-go/l05-database-model/) | ✅ |
| l06 | [Dynamic templates: data, functions, a cache and safe rendering](14-services-in-go/l06-dynamic-templates/) | ✅ |
| l07 | [Middleware: security headers, request logs and panic recovery](14-services-in-go/l07-middleware/) | ✅ |
| l08 | [Forms and validation](14-services-in-go/l08-forms-validation/) | ✅ |
| l09 | [Sessions in MySQL and flash messages](14-services-in-go/l09-sessions/) | ✅ |
| l10 | [A configured `http.Server`: TLS and timeouts](14-services-in-go/l10-https-server/) | ✅ |
| l11 | [Accounts: password hashing, login sessions, authorization and CSRF](14-services-in-go/l11-authentication/) | ✅ |
| l12 | [Request context: carrying per-request facts through the middleware chain](14-services-in-go/l12-request-context/) | ✅ |
| l13 | [One binary: embedding templates and static files](14-services-in-go/l13-embed-single-binary/) | ✅ |
| l14 | [Testing a Go web service at every level](14-services-in-go/l14-testing/) | ✅ |
| l15 | [Growing a service: debug mode, a JSON endpoint and account pages](14-services-in-go/l15-account-and-api/) | ✅ |
| l16 | [A small, non-root, multi-stage image](14-services-in-go/l16-container-image/) | ✅ |
| l17 | [A CI pipeline: test, build, push by commit](14-services-in-go/l17-ci-pipeline/) | ✅ |
| l18 | [Run it on Kubernetes](14-services-in-go/l18-deploy-k3d/) | ✅ |
| l19 | [Health endpoints, probes and graceful shutdown](14-services-in-go/l19-probes-shutdown/) | ✅ |
| l20 | [REST API design: resources, HTTP semantics and a contract you can test](14-services-in-go/l20-rest-api-design/) | ✅ |
| l21 | [gRPC services: protobuf contracts, deadlines, status codes and load balancing](14-services-in-go/l21-grpc-services/) | ✅ |
| l22 | [Microservice communication: calls, events, and the failures between them](14-services-in-go/l22-microservice-communication/) | ✅ |
| l23 | [Testing APIs between services: contracts, fuzzing and load](14-services-in-go/l23-api-and-service-testing/) | ✅ |
| l24 | [Event-driven architecture: events as the record, not just the message](14-services-in-go/l24-event-driven-architecture/) | ✅ |
| l25 | [Serverless with Go: event handlers on Cloud Run (and Lambda)](14-services-in-go/l25-serverless-with-go/) | ✅ |
| l26 | [Serverless infrastructure as code, and running it](14-services-in-go/l26-serverless-iac-and-ops/) | ✅ |

## 15 Platform engineering

Internal developer platforms, golden paths, platform as a product, anti-patterns.
*(Oliver et al.; Korbacher et al.; Bachlmayr et al.)*
**Drills** ([15-platform-engineering/drills](15-platform-engineering/README.md#drills)): p1, p2, p3, p4, p5, p6, p7, p8

| # | Lesson | Status |
|---|---|---|
| l01 | [Platform as a product: users, team shapes, golden paths and a roadmap from evidence](15-platform-engineering/l01-platform-as-a-product/) | ✅ |
| l02 | [Platform architecture: layers, control planes and the platform API](15-platform-engineering/l02-platform-architecture-and-control-planes/) | ✅ |
| l03 | [Measuring platforms: DORA, SPACE, developer experience and honest numbers](15-platform-engineering/l03-measuring-platforms/) | ✅ |
| l04 | [Anti-patterns, technical debt and cost: reviewing a platform like an architect](15-platform-engineering/l04-anti-patterns-and-tech-debt/) | ✅ |

## 16 AI-assisted engineering and agents

Building agents and tools in Go, agentic coding workflows, guardrails for AI in platform work.
*(Blackwell; Patil & Patil; Crocker; Isberg)*

| # | Lesson | Status |
|---|---|---|
| l01 | [LLM fundamentals for engineers: tokens, sampling, tool calls and failure modes](16-ai-assisted-engineering/l01-llm-fundamentals-for-engineers/) | ✅ |
| l02 | [Building an agent loop: tools, budgets, context, traces and evals](16-ai-assisted-engineering/l02-building-an-agent-loop/) | ✅ |
| l03 | [MCP and tool servers: publishing platform tools to every agent](16-ai-assisted-engineering/l03-mcp-and-tool-servers/) | ✅ |
| l04 | [Guardrails and safe agentic workflows](16-ai-assisted-engineering/l04-guardrails-and-safe-agentic-workflows/) | ✅ |
| l05 | [Spec-driven agentic workflows: intent as the source of truth](16-ai-assisted-engineering/l05-spec-driven-agentic-workflows/) | ✅ |
| l06 | [Governing AI in platform teams: standards, review, measurement, cost and data](16-ai-assisted-engineering/l06-governing-ai-in-platform-teams/) | ✅ |

## 17 Interview and review

Kubernetes interview drills, anti-pattern reviews, capstones. *(Vedmich & Dovnar)*
**Drills** ([17-interview-review/drills](17-interview-review/README.md#drills)): *e1*, *e2*, *e3*, system-design (sd01-sd13)

| # | Lesson | Status |
|---|---|---|
| l01 | [Kubernetes deep review: the answers that separate senior from staff](17-interview-review/l01-kubernetes-deep-review/) | ✅ |
| l02 | [Troubleshooting gauntlet: many faults, one clock](17-interview-review/l02-troubleshooting-gauntlet/) | ✅ |
| l03 | [System design for platforms: running the discussion](17-interview-review/l03-system-design-for-platforms/) | ✅ |
| l04 | [The first 90 days: ramping on a large platform as a staff engineer](17-interview-review/l04-first-90-days/) | ✅ |

## 18 GCP foundations in depth

Resource hierarchy and IAM, organization policies, networking (Shared VPC, firewall policies, Private
Google Access, Cloud NAT, VPC Service Controls), landing zones and the project factory as code, build
and delivery (Artifact Registry, Cloud Build, Cloud Deploy), and operating the org from its audit logs
and asset inventory. All challenges run offline, with no GCP account.
*(Chowdhary & Kulkarni; Costa & Hodun; Madamanchi; Ipsale & Gilioli)*

| # | Lesson | Status |
|---|---|---|
| l01 | [Resource hierarchy and IAM: inheritance, roles, service accounts and impersonation, conditions, deny policies](18-gcp-foundations/l01-hierarchy-and-iam/) | ✅ |
| l02 | [Organization policies and guardrails: list and boolean constraints, inheritance, custom constraints, dry run](18-gcp-foundations/l02-org-policies/) | ✅ |
| l03 | [Networking: global VPCs, firewall rules and policies, Shared VPC, Private Google Access, Cloud NAT, private GKE, VPC Service Controls](18-gcp-foundations/l03-networking/) | ✅ |
| l04 | [Landing zones as code: stages, state and identities, the project factory, Config Connector vs Terraform](18-gcp-foundations/l04-landing-zones-as-code/) | ✅ |
| l05 | [Build and delivery: Artifact Registry, Cloud Build, Cloud Deploy, Binary Authorization](18-gcp-foundations/l05-build-and-delivery/) | ✅ |
| l06 | [Operating an org: audit logs, sinks, Security Command Center, Asset Inventory, quotas](18-gcp-foundations/l06-operating-an-org/) | ✅ |

## 19 PKI, TLS and secrets

Certificate authorities and chains, debugging TLS, mutual TLS and workload identity, cert-manager,
secret stores with per-tenant identity, and the day-2 work of expiry monitoring, rotation and leak
response. GCP first (CAS, Certificate Manager, Secret Manager, Workload Identity Federation, Cloud
KMS), with AWS equivalents. Builds on f02's TLS section.
*(Soto Bueno & Block; Rosso et al.; Strong & Lancey; Domingus & Arundel)*

| # | Lesson | Status |
|---|---|---|
| l01 | [PKI from the ground up: CAs, chains, constraints, key usage, lifetimes, revocation](19-pki-tls-secrets/l01-pki-fundamentals/) | ✅ |
| l02 | [Debugging TLS: reading s_client, chains, names, clocks, trust stores in images](19-pki-tls-secrets/l02-debugging-tls/) | ✅ |
| l03 | [Mutual TLS and workload identity: who verifies whom, SPIFFE IDs, meshes](19-pki-tls-secrets/l03-mtls/) | ✅ |
| l04 | [cert-manager: issuers, Certificates, Ingress, renewal, trust distribution](19-pki-tls-secrets/l04-cert-manager/) | ✅ |
| l05 | [Secrets: stores, identity and delivery (Secret Manager, Workload Identity, ESO, CSI, KMS)](19-pki-tls-secrets/l05-secrets-delivery/) | ✅ |
| l06 | [Operating PKI and secrets: expiry monitoring, rotation runbooks, leak response, design review](19-pki-tls-secrets/l06-operating-pki-and-secrets/) | ✅ |

## 20 Python for automation

Platform scripts that fail loudly and safely, CLIs people can trust, HTTP APIs with retries and
pagination, the Google Cloud and Kubernetes SDKs, testing with pytest (graded by mutation), and
shipping a tool as a locked package, a slim non-root image and a least-privilege CronJob.
*(Gift, Behrman, Deza & Gheorghiu; Okken)*

| # | Lesson | Status |
|---|---|---|
| l01 | [Python for platform scripts: layout, subprocess, logging, config](20-python-automation/l01-platform-scripts/) | ✅ |
| l02 | [Building CLIs: argparse, click and Typer, output formats, dry runs, signals](20-python-automation/l02-building-clis/) | ✅ |
| l03 | [Working with data and APIs: JSON, YAML, HTTP clients, retries and pagination](20-python-automation/l03-data-and-apis/) | ✅ |
| l04 | [Cloud and Kubernetes SDKs: credentials, pagination, retries, patch and watch](20-python-automation/l04-cloud-and-k8s-sdks/) | ✅ |
| l05 | [Testing with pytest: fixtures, parametrize, fakes at the boundary, coverage](20-python-automation/l05-testing-with-pytest/) | ✅ |
| l06 | [Shipping Python tools: packaging, locks, CI gates, images and CronJobs](20-python-automation/l06-shipping-python-tools/) | ✅ |

## 21 Cloud cost and FinOps

Reading a cloud bill, allocating it to owners, paying less per unit and using fewer units, and running
all of it as a routine. GCP and GKE first, with the AWS equivalent in every lesson. Builds to one
conversation: "the bill went up; why, who owns it, and what do we change?" Runs locally on synthetic
billing data and the `practice` cluster.
*(Storment & Fuller; Bachlmayr et al.; Korbacher et al.; Orr)*

| # | Lesson | Status |
|---|---|---|
| l01 | [The FinOps model: who owns cloud cost, and how to tell good spend from bad](21-cost-finops/l01-finops-model/) | ✅ |
| l02 | [Reading the bill: the billing export, credits, and "what changed this month?"](21-cost-finops/l02-reading-the-bill/) | ✅ |
| l03 | [Allocation: projects, labels, and who pays for a shared cluster](21-cost-finops/l03-allocation/) | ✅ |
| l04 | [Rate optimization: committed use discounts, sustained use, Spot, and when not to commit](21-cost-finops/l04-rate-optimization/) | ✅ |
| l05 | [Usage optimization: rightsizing, bin-packing, idle resources and the hidden lines](21-cost-finops/l05-usage-optimization/) | ✅ |
| l06 | [Operating it: budgets, anomaly alerts, guardrails and the monthly cost review](21-cost-finops/l06-operating-finops/) | ✅ |

## 22 Linux performance and debugging

"The node is slow and nobody knows why", worked with a method instead of a favourite tool: USE and
RED, then CPU, memory, disk and filesystems, network and system calls, and eBPF, each applied to a
host and to containers on Kubernetes, where the saturated resource is often a cgroup limit on a node
that looks idle. Runs locally in capped Docker containers and on the `practice` cluster, with no root
needed.
*(Gregg; Rice)*

| # | Lesson | Status |
|---|---|---|
| l01 | [Method first: USE, RED, a first-minute checklist, and why averages lie](22-linux-performance/l01-method-use-red/) | ✅ |
| l02 | [CPU: load, run queues, throttling and profiles](22-linux-performance/l02-cpu/) | ✅ |
| l03 | [Memory: page cache, working set, pressure and the OOM killer](22-linux-performance/l03-memory/) | ✅ |
| l04 | [Disk and filesystems: IOPS, latency, queues, fsync, and "full" that isn't](22-linux-performance/l04-disk-and-filesystems/) | ✅ |
| l05 | [Network and syscalls: ss, nstat, DNS, strace and /proc](22-linux-performance/l05-network-and-syscalls/) | ✅ |
| l06 | [eBPF for observability: tracing the kernel safely, and the tools built on it](22-linux-performance/l06-ebpf-observability/) | ✅ |

## 23 Helm and Kustomize in depth

Releases and their stored state, chart authoring and values schemas, dependencies, library charts
and OCI registries (Artifact Registry), chart testing and hooks, Kustomize overlays, components,
patches and generators, how Argo CD, Flux and Config Sync render each, and the upgrade traps
(immutable fields, CRDs, renames, ownership) that decide whether a packaging change ships.
*(Butcher, Farina & Dolitsky; Domingus & Arundel; Rosso et al.)*

| # | Lesson | Status |
|---|---|---|
| l01 | [Helm releases: revisions, state, upgrades and failed releases](23-helm-kustomize/l01-helm-releases/) | ✅ |
| l02 | [Writing charts: templates, values, schemas and helpers](23-helm-kustomize/l02-writing-charts/) | ✅ |
| l03 | [Chart dependencies, library charts and OCI registries](23-helm-kustomize/l03-dependencies-and-oci/) | ✅ |
| l04 | [Testing charts: lint, schema checks, unit tests, chart tests and hooks](23-helm-kustomize/l04-testing-charts/) | ✅ |
| l05 | [Kustomize in depth: bases, overlays, components, patches and generators](23-helm-kustomize/l05-kustomize/) | ✅ |
| l06 | [Choosing and operating: Helm vs Kustomize, GitOps rendering, and upgrade traps](23-helm-kustomize/l06-choosing-and-operating/) | ✅ |

## 24 Zero trust

No implicit trust from network location: NIST SP 800-207 and 800-207A (tenets, policy engine,
administrator and enforcement point, deployment models), workload identity with SPIFFE and
SPIRE, default-deny segmentation and why labels aren't identity, Istio mTLS with authorization
by principal and admission guardrails, BeyondCorp-style identity-aware access for people and
devices (and where SASE, SSE and ZTNA fit), and the GCP controls (IAP, access levels, Workload
Identity Federation, VPC Service Controls, Binary Authorization) with their AWS equivalents.
*(Rais, Morillo, Gilman & Barth)*

| # | Lesson | Status |
|---|---|---|
| l01 | [The zero-trust model: tenets, PE/PA/PEP, trust algorithms, why the perimeter fails](24-zero-trust/l01-zero-trust-model/) | ✅ |
| l02 | [Workload identity: SPIFFE IDs, SVIDs, SPIRE attestation and registration](24-zero-trust/l02-workload-identity/) | ✅ |
| l03 | [The network tier: default-deny segmentation, and why labels aren't identity](24-zero-trust/l03-network-policy/) | ✅ |
| l04 | [The identity tier: Istio mTLS, authorization by principal, admission guardrails](24-zero-trust/l04-mesh-authorization/) | ✅ |
| l05 | [Users and devices: BeyondCorp, identity-aware proxies, short-lived sessions, SASE/ZTNA](24-zero-trust/l05-users-and-devices/) | ✅ |
| l06 | [Zero trust on the cloud: IAP, access levels, Workload Identity Federation, VPC-SC, Binary Authorization; AWS equivalents](24-zero-trust/l06-cloud-zero-trust/) | ✅ |
