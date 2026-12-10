# 13 Extending Kubernetes with Go

The API machinery from Go, client-go informers and work queues, CustomResourceDefinitions
with validation, and operators built with controller-runtime. *(Hausenblas & Schimanski;
Doak & Justice; Kubernetes Cookbook)*

Modules [05](../05-kubernetes-core/) and [07](../07-kubernetes-production/) used the API
from `kubectl`; this one writes the programs on the other side of it. Each lesson builds
on the last: l01 is the raw API from Go (discovery, conflicts, server-side apply,
watches), l02 builds a controller out of client-go's parts, l03 designs and validates a
platform API as a CRD, and l04 gives that API an operator with controller-runtime. The
main source, *Programming Kubernetes*, predates most of today's tooling; the lessons teach
current APIs (`apiextensions.k8s.io/v1`, CEL validation rules, server-side apply, typed
work queues, controller-runtime v0.23) and say where the book's approach is dated.

Every challenge runs against the k3d `practice` cluster. Namespaced objects live in
`m13-*` namespaces; cluster-scoped objects (CRDs, tenant namespaces) use API groups under
`course.example.dev`, are named `m13-*` or labelled `course=platform-engineering`, and
are removed by each `teardown.sh`.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [API machinery: groups, versions, kinds, resources, discovery, conflicts, server-side apply, watches from Go](l01-api-machinery/) | build: a CLI with a conflict-safe update, a server-side apply for any kind, and a watch that survives a cut connection | Go 1.25+, k3d `practice`, kubectl, jq |
| l02 | [client-go: informers, listers, work queues, the controller loop, leader election](l02-client-go-informers/) | build: a plain client-go controller graded through a counting proxy for convergence, restarts and silence | Go 1.25+, k3d `practice`, kubectl, jq |
| l03 | [CustomResourceDefinitions: API design, structural schemas, defaults, CEL rules, subresources, versions](l03-crds-and-validation/) | build: the `TenantNamespace` CRD, graded by good and bad objects sent to the API server | k3d `practice` (Kubernetes 1.30+), kubectl, jq |
| l04 | [Operators with controller-runtime: reconcilers, ownership and GC, finalizers, conditions, Kubebuilder, testing](l04-operators-controller-runtime/) | build: the `TenantNamespace` operator, graded across drift, invalid specs, deletes and a restart | Go 1.25+, k3d `practice`, kubectl, jq |

Order: in order. l02 reuses l01's watch and conflict rules; l04 implements the API
designed in l03 (with its own copy of the CRD, so you can do l04 even if your l03 is
unfinished).

## Prerequisites

- [f07 Kubernetes mental model](../00-fundamentals/f07-kubernetes-mental-model/):
  controllers, reconciliation, client-side and server-side apply.
- [05/l05 etcd, watches and resourceVersion](../05-kubernetes-core/l05-etcd-watches/):
  409 Conflict, list-then-watch, 410 Gone and bookmarks, which l01 redoes in Go.
- [07/l01 RBAC](../07-kubernetes-production/l01-multi-tenancy-and-rbac/) and
  [07/l02 admission](../07-kubernetes-production/l02-admission-and-policy/): the request
  path, and CEL from ValidatingAdmissionPolicy, which l03 reuses inside CRDs.
- [02 Go concurrency](../02-go-concurrency/), especially l03 (context and cancellation)
  and l04 (worker pools, rate limits): controllers are long-running concurrent programs.
- [03 Go for DevOps tooling](../03-go-devops-tooling/): CLI structure and talking to
  remote APIs.
- Go 1.25 or newer (tested with 1.27), and the k3d `practice` cluster (tested on
  Kubernetes 1.35).

## How the Go challenges work

l01, l02 and l04 are Go modules. `setup.sh` copies `starter/` to `work/` (git-ignored),
including a `vendor/` directory with client-go v0.35 (and, in l04, controller-runtime
v0.23), so everything builds offline and the grade is reproducible. `verify.sh` copies
`work/` to a temporary directory, requires `gofmt -l` to list nothing and `go vet` to be
clean, builds with `-mod=vendor`, and runs your program against the cluster. It checks
what the program does (objects, output, exit codes, and in l02 and l04 the API requests
it makes, through a small counting proxy), never how you wrote it.

The vendored libraries are the same versions in all three, so the repository stores them
once. Use only packages that are in `vendor/`; each starter's `deps.go` keeps the ones you
might need there.

## Further reading

- *Programming Kubernetes* (Michael Hausenblas & Stefan Schimanski): ch. 1-3 with l01 and
  l02, ch. 4, 5, 8 and 9 with l03, ch. 6 and 7 with l04. Appendix A is a list of links.
- *Go for DevOps* (John Doak & David Justice), ch. 14 "Deploying and Building Applications
  in Kubernetes": client-go, CRDs and a Kubebuilder operator.
- *Kubernetes Cookbook* (Sameer Naik, Sébastien Goasguen & Jonathan Michaux), 2nd ed.,
  ch. 15 "Extending Kubernetes".
- Kubernetes documentation, Extending Kubernetes:
  <https://kubernetes.io/docs/concepts/extend-kubernetes/>
- The Kubebuilder book: <https://book.kubebuilder.io/>
