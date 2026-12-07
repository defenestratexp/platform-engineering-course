# Curriculum

Modules are in study order. **★ = Week-1 track**: do these first if you have limited time
before starting on a platform team. Lessons are added as they're written; a module with no
lessons yet lists what it will cover.

Status: ✅ written and verified · 🚧 in progress · 📋 planned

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

## 01 Go core ★
Types, composite types, functions, pointers, methods and interfaces, generics, errors, modules,
the standard library, testing. *(Bodner; Yadav)*

## 02 Go concurrency ★
Goroutines, channels, select, sync and atomics, context and cancellation, patterns (pipelines,
fan-out/fan-in, worker pools, rate limiting), races and leaks. *(Cox-Buday; Bodner)*

## 03 Go for DevOps tooling ★
CLIs (flags, cobra, config, output formats), files and processes, HTTP clients, calling cloud
and Kubernetes APIs, packaging and releasing tools. *(Gerardi; Doak & Justice; Polat)*

## 04 Containers
Image building, multi-stage and minimal images, registries, scanning, runtime security,
Compose for local stacks. *(Schenker)* · ported: Compose drills a1-a6

## 05 Kubernetes core ★
Architecture and the control plane, the API and etcd, scheduling, the kubelet and pod
lifecycle, workloads, configuration, storage. *(Love & Vyas; Kubernetes Cookbook; Levan)*
· ported: drills b1-b11

## 06 Kubernetes networking ★
CNI, Services and kube-proxy, DNS (including ndots), Ingress and Gateway API, NetworkPolicy,
service mesh basics. *(Strong & Lancey)* · ported: tls-dns and lb drills

## 07 Running Kubernetes in production ★
Multi-tenancy, RBAC, admission control, Pod Security, secrets, autoscaling, upgrades,
Helm. *(Rosso, Lander & Brand; Domingus & Arundel)*

## 08 Terraform ★
Language, state and backends, modules and module design, refactoring (`moved`, `import`),
testing, secrets and sensitive values, pipelines. *(Hafner)* · ported: Terraform drills

## 09 Managed Kubernetes and cloud ★
EKS and GKE side by side: cluster networking, node groups and pools, IRSA and Workload
Identity, load balancers, multi-region design. ☁ labs, Terraform-built.
*(Orr; Shrivastava et al.)* · ported: aws h1-h3

## 10 CI/CD and GitOps
Pipelines, Argo CD, progressive delivery, promotion between environments.
*(Domingus & Arundel; Berton)* · ported: ci-cd g1-g3

## 11 DevSecOps
Supply chain (SBOMs, signing, admission), secrets management, policy as code, scanning in
pipelines, compliance environments. *(Swaraj; Rosso et al.)*

## 12 Observability and incidents
Metrics, logs, traces, Prometheus and alerting, SLOs, incident response and postmortems.
*(Domingus & Arundel; Cade)*

## 13 Extending Kubernetes with Go
client-go, informers and work queues, CRDs, controllers and operators. *(Hausenblas &
Schimanski)*

## 14 Services in Go
REST APIs, gRPC, microservice patterns, event-driven design, serverless.
*(Espino; Babal; Shuiskov; Stack; Labouardy)* · ported: the Snippetbox build track

## 15 Platform engineering
Internal developer platforms, golden paths, platform as a product, anti-patterns.
*(Oliver et al.; Korbacher et al.; Bachlmayr et al.)*

## 16 AI-assisted engineering and agents
Building agents and tools in Go, agentic coding workflows, guardrails for AI in platform work.
*(Blackwell; Patil & Patil; Crocker; Isberg)*

## 17 Interview and review
Kubernetes interview drills, anti-pattern reviews, capstones. *(Vedmich & Dovnar)*
