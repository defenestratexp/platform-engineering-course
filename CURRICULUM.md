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

## 02 Go concurrency ★
Goroutines, channels, select, sync and atomics, context and cancellation, patterns (pipelines,
fan-out/fan-in, worker pools, rate limiting), races and leaks. *(Cox-Buday; Bodner)*

## 03 Go for DevOps tooling ★
CLIs (flags, cobra, config, output formats), files and processes, HTTP clients, calling cloud
and Kubernetes APIs, packaging and releasing tools. *(Gerardi; Doak & Justice; Polat)*
**Drills** ([03-go-devops-tooling/drills](03-go-devops-tooling/README.md#drills)): s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11, s12, s13

## 04 Containers
Image building, multi-stage and minimal images, registries, scanning, runtime security,
Compose for local stacks. *(Schenker)*
**Drills** ([04-containers/drills](04-containers/README.md#drills)): a1, *a2*, *a3*, *a4*, *a5*, *a6*

## 05 Kubernetes core ★
Architecture and the control plane, the API and etcd, scheduling, the kubelet and pod
lifecycle, workloads, configuration, storage. *(Love & Vyas; Kubernetes Cookbook; Levan)*
**Drills** ([05-kubernetes-core/drills](05-kubernetes-core/README.md#drills)): b1, b2, b3, b4, b7, b8, b9, b12, b13, b14

## 06 Kubernetes networking ★
CNI, Services and kube-proxy, DNS (including ndots), Ingress and Gateway API, NetworkPolicy,
service mesh basics. *(Strong & Lancey)*
**Drills** ([06-kubernetes-networking/drills](06-kubernetes-networking/README.md#drills)): i1, *i2*, i3, i4, k1, k2

## 07 Running Kubernetes in production ★
Multi-tenancy, RBAC, admission control, Pod Security, secrets, autoscaling, upgrades,
Helm. *(Rosso, Lander & Brand; Domingus & Arundel)*
**Drills** ([07-kubernetes-production/drills](07-kubernetes-production/README.md#drills)): b5, b6, b10, b11

## 08 Terraform ★
Language, state and backends, modules and module design, refactoring (`moved`, `import`),
testing, secrets and sensitive values, pipelines. *(Hafner)*
**Drills** ([08-terraform/drills](08-terraform/README.md#drills)): c1, c2, c3, c4, c5, c6, c7, c8, c9, c10

## 09 Managed Kubernetes and cloud ★
EKS and GKE side by side: cluster networking, node groups and pools, IRSA and Workload
Identity, load balancers, multi-region design. ☁ labs, Terraform-built.
*(Orr; Shrivastava et al.)*
**Drills** ([09-managed-kubernetes-cloud/drills](09-managed-kubernetes-cloud/README.md#drills)): *h1*, *h2*, *h3*

## 10 CI/CD and GitOps
Pipelines, Argo CD, progressive delivery, promotion between environments.
*(Domingus & Arundel; Berton)*
**Drills** ([10-cicd-gitops/drills](10-cicd-gitops/README.md#drills)): g1, g2, *g3*

## 11 DevSecOps
Supply chain (SBOMs, signing, admission), secrets management, policy as code, scanning in
pipelines, compliance environments. *(Swaraj; Rosso et al.)*
**Drills** ([11-devsecops/drills](11-devsecops/README.md#drills)): j1, j2

## 12 Observability and incidents
Metrics, logs, traces, Prometheus and alerting, SLOs, incident response and postmortems.
*(Domingus & Arundel; Cade)*
**Drills** ([12-observability/drills](12-observability/README.md#drills)): *d1*, *d2*, *d3*

## 13 Extending Kubernetes with Go
client-go, informers and work queues, CRDs, controllers and operators. *(Hausenblas &
Schimanski)*

## 14 Services in Go
REST APIs, gRPC, microservice patterns, event-driven design, serverless.
*(Espino; Babal; Shuiskov; Stack; Labouardy)* · ported: the Snippetbox build track

## 15 Platform engineering
Internal developer platforms, golden paths, platform as a product, anti-patterns.
*(Oliver et al.; Korbacher et al.; Bachlmayr et al.)*
**Drills** ([15-platform-engineering/drills](15-platform-engineering/README.md#drills)): p1, p2, p3, p4, p5, p6, p7, p8

## 16 AI-assisted engineering and agents
Building agents and tools in Go, agentic coding workflows, guardrails for AI in platform work.
*(Blackwell; Patil & Patil; Crocker; Isberg)*

## 17 Interview and review
Kubernetes interview drills, anti-pattern reviews, capstones. *(Vedmich & Dovnar)*
**Drills** ([17-interview-review/drills](17-interview-review/README.md#drills)): *e1*, *e2*, *e3*, system-design (sd01-sd13)
