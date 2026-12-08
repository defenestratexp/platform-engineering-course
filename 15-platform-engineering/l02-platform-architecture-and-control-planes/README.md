# l02 Platform architecture: layers, control planes and the platform API

By the end you can describe a platform in layers (infrastructure, control plane,
developer interface), explain why Kubernetes is used as a control plane for far more than
containers, compare the ways to build a higher-level abstraction (CRD plus controller,
Crossplane compositions, KRO, client-side rendering), design a small developer-facing API
with a deliberate field budget, and say how you would version and evolve it without
breaking 400 services.

## Why it matters on a platform team

The single most consequential thing a platform team designs is the *interface* developers
write against. Get it too thin and every team still needs to know Deployments, PDBs, HPAs
and NetworkPolicies by heart. Get it too thick and you have reinvented the Kubernetes API
with worse docs, and every new need becomes a ticket to add a field. Once 400 services use
it, every field is a promise you maintain for years. A Staff engineer is expected to argue
for a specific shape, and to say what goes in the API, what goes in platform defaults, and
what stays the team's business.

## Concepts

### Three layers

Most platform reference architectures (the CNCF Platforms White Paper, the
platformengineering.org reference models, the six "planes" in *Platform Engineering for
Architects*) slice the same way at the coarsest level:

| Layer | What lives there | Who changes it |
|---|---|---|
| **Developer interface** | the API developers write (a `WebService`, a database claim), CLIs, templates, the portal | platform team designs it; developers use it |
| **Control plane** | the controllers, compositions, policies and pipelines that turn an intent into real resources, and keep them that way | platform team |
| **Infrastructure / resources** | clusters, networks, cloud databases, DNS zones, identity, registries | platform team and specialist teams underneath |

Cutting across all three: **security and identity** (who may do what, and proving it),
**observability** (every capability emits the signals needed to know it works), and
**delivery** (how the platform itself is built, tested and released). The split matters
because each layer changes at a different speed and for different reasons. The developer
interface should change slowly and compatibly; the infrastructure underneath can change
under it (a new node pool, a different database tier) without developers noticing.

### Kubernetes as a control plane

A **control plane** keeps actual state matching desired state. Kubernetes does this with
**controllers**: each watches some objects, compares what they ask for with what exists,
and acts to close the gap, forever. Two properties make this model attractive for a
platform, beyond running containers:

- **Declarative promises, not imperative steps.** A pipeline that *runs steps* (create the
  database, then the user, then the secret) owns every failure path: partial failure,
  retry, rollback, drift a month later. A controller that *holds a declaration* ("this
  database should exist with these properties") keeps converging. If someone deletes the
  secret by hand, it comes back.
- **One API surface for everything.** RBAC, admission policy, audit logging, GitOps sync,
  `kubectl explain`, and watches all work the same for a `Deployment`, a cloud database
  modelled as a custom resource, and your own `WebService`. That is a lot of
  infrastructure you don't have to build.

The cost is real too: controllers are long-running distributed programs you now operate,
every CRD adds load to the API server and etcd, and debugging moves from "read the
pipeline log" to "read the conditions on five objects".

### Ways to build an abstraction

Given a developer intent ("run my HTTP service", "give me a Postgres database"), there are
four common ways to turn it into real resources:

1. **Client-side rendering.** A program or template (Helm, Kustomize, cdk8s, a small
   renderer) runs in CI or in a GitOps tool and produces plain Kubernetes objects. Simple,
   testable as a pure function (input in, objects out), easy to preview in a pull request.
   But nothing reconciles the *abstraction* itself: a later change to the platform defaults
   only reaches a service when its manifests are rendered again.
2. **CRD plus a controller (an operator).** The intent is a custom resource; a controller
   you write renders and reconciles it in the cluster (module
   [13/l04](../../13-extending-kubernetes/l04-operators-controller-runtime/)). Full control
   and live reconciliation, at the cost of writing and running a controller.
3. **Compositions.** **Crossplane** lets you define a new API (a CompositeResourceDefinition,
   XRD) and a **Composition** that says which resources to create for it, using a pipeline
   of composition functions (patch-and-transform, Go templates, KCL, Python). Crossplane's
   providers model cloud resources as Kubernetes objects too, so one composition can make a
   Deployment *and* a Cloud SQL instance. In Crossplane v2, composite resources can be
   namespaced and can compose any Kubernetes resource, which makes it a general
   abstraction engine rather than only an infrastructure one. **KRO** (Kube Resource
   Orchestrator) is a newer, smaller take: a `ResourceGraphDefinition` declares a new API
   with a compact schema plus the resources it expands into, wired together with CEL
   expressions, and KRO generates the CRD and runs the controller for you.
4. **A platform orchestrator outside Kubernetes** (Humanitec-style score files, a portal
   backend calling cloud APIs). Fine when much of the estate isn't on Kubernetes; it brings
   its own API, RBAC and audit model to integrate.

You can mix them: a CRD whose schema the API server validates, rendered client-side in the
GitOps pipeline today, with the same renderer moved into a controller later. That path is
what the challenge sets up. The important design decision is the *API*; the engine behind
it can change.

### Designing the developer-facing API

A platform API should be small and opinionated. Some rules that hold up:

- **Ask for intent, not implementation.** `tier: critical` instead of `replicas`,
  `minAvailable`, `topologySpreadConstraints`. `size: m` instead of CPU and memory numbers.
  `exposure: public` instead of a gateway route, a certificate and a DNS record. The
  platform maps intent to implementation, and can change the mapping later without
  touching anyone's manifests.
- **Defaults carry the policy.** Every field a developer omits gets the platform's
  default, applied by the API server (OpenAPI `default`), so the stored object shows what
  is actually in force.
- **Validate at the front door.** Reject `:latest` images, privileged ports and unknown
  values when the developer runs `kubectl apply`, with a message they can act on, rather
  than letting a controller fail ten minutes later (validation design is covered in depth
  in [13/l03](../../13-extending-kubernetes/l03-crds-and-validation/)).
- **No escape-hatch fields in the main API.** A `podTemplate` override field turns the
  abstraction into a leaky copy of the Deployment API, and every team that uses it falls
  off the upgrade path. Offer a real escape hatch instead: a team can manage plain
  Kubernetes objects if they meet the same admission policies.
- **Keep a field budget.** Count the leaf fields developers can set. Each new one needs a
  reason, a default, validation, docs, and support forever. A budget forces the
  conversation "should this be a field, a platform default, or a separate API?".

What is *not* in the API matters as much. In the challenge's `WebService`, the developer
never sets security context, probes' mechanics, resource numbers, replica counts, PDBs or
network rules directly; the platform derives all of them. That is how one policy change
(say, a new seccomp requirement) reaches every service on the next render.

### Ownership, garbage collection and server-side apply

Generated objects should carry an **ownerReference** to the custom resource they came
from, with `controller: true`. Kubernetes' garbage collector then deletes them when the
owner is deleted: no orphaned Deployments after a service is retired. Applying generated
objects with **server-side apply** and a dedicated field manager means the platform owns
exactly the fields it sets, conflicts with other writers are detected rather than silently
overwritten, and a field the platform stops setting is removed on the next apply.

One trap: a Deployment rendered with `spec.replicas` fights its HorizontalPodAutoscaler.
Every re-render resets the count, and the HPA scales it back. When an HPA owns scaling, the
rendered Deployment leaves `replicas` out.

### Multi-tenancy

Most internal platforms on Kubernetes use **namespace-per-team (and environment)** with
RBAC, ResourceQuota, LimitRange, NetworkPolicy and admission policy as the tenancy
boundary (module [07/l01](../../07-kubernetes-production/l01-multi-tenancy-and-rbac/) and
[07/l02](../../07-kubernetes-production/l02-admission-and-policy/)). Ownership flows from
the namespace: a label on the namespace names the team, the platform's onboarding sets it,
and everything generated inside inherits it. Generated objects that can't be attributed to
a team are where cost reports and incident routing go to die, so a renderer or controller
should refuse to act in a namespace with no owner rather than create unowned resources.

Stronger isolation (separate clusters per tenant, virtual clusters, separate node pools)
costs more and is usually reserved for regulatory boundaries. Under FedRAMP, for example,
production and non-production are separated by design (separate clusters and projects), and
the authorisation boundary decides what may share infrastructure at all.

### Service catalog and scaffolder

A **service catalog** (Backstage's is the common one) records every component, its owner,
its lifecycle, its APIs and its dependencies, usually from a `catalog-info.yaml` in each
repository. A **scaffolder** (Backstage Software Templates) creates new components from a
template: fetch a skeleton, fill in parameters, publish the repo, register it in the
catalog. The catalog is how the platform knows who owns what; the scaffolder is how new
services start on the golden path. Drill
[p7](../drills/p7-golden-path-template/) builds a template; this lesson is about the API that
template's services deploy through.

### Versioning a platform API

A platform API is a public API with internal customers. The rules from module drill
[p1](../drills/p1-api-breaking-changes/) apply: adding an optional field with a default is
compatible; removing a field, making one required, or narrowing an enum is breaking. For
CRDs:

- **Version names signal stability:** `v1alpha1` (may change or vanish), `v1beta1`
  (shape mostly settled, migration path promised), `v1` (compatible changes only).
- **Several versions can be served at once.** One is the storage version; the API server
  converts between them, either trivially (schemas identical, `conversion: None`) or through
  a **conversion webhook** you run.
- **A deprecation needs a timeline and data.** Mark the old version `deprecated: true` with a
  `deprecationWarning` (kubectl prints it on every use), count who still uses it, migrate
  the stored objects (`storageVersionMigration`, or read-and-rewrite), and only then stop
  serving it.
- **Defaults are part of the contract.** Changing a default changes behaviour for everyone
  who omitted the field. Treat it like a breaking change: announce it, and prefer a new
  value developers opt into.

## Try it

You need the k3d `practice` cluster. From `challenge/`:

```bash
./setup.sh
kubectl apply --server-side -f work/crd.yaml
kubectl get crd webservices.l02.course.example.dev
kubectl apply -f samples/indexer.yaml
kubectl -n m15-l02-search get webservice indexer -o yaml
```

The starter CRD accepts the object and stores nothing but what you sent: no defaults.
Now send something the platform should never accept:

```bash
kubectl -n m15-l02-search create --dry-run=server --validate=strict -f - <<'EOF'
apiVersion: l02.course.example.dev/v1alpha1
kind: WebService
metadata: {name: bad}
spec: {image: "registry.example.com/x:latest", replicas: 50, privileged: true}
EOF
```

It is accepted. Fixing that is half the challenge.

Feed the stored object to the starter renderer, exactly as `verify.sh` does:

```bash
NS=m15-l02-search
jq -n --argjson ws "$(kubectl -n $NS get webservice indexer -o json)" \
      --argjson ns "$(kubectl get namespace $NS -o json)" \
      '{webService: $ws, namespace: $ns}' | work/render
```

You get one bare Deployment. Pipe the output to `kubectl apply --dry-run=server -f -` to
let the API server validate what you render while you work, and to
`kubectl apply --server-side --field-manager=webservice-renderer -f -` to create it.

Look at how ownership works. After applying a rendered Deployment that carries an
ownerReference, delete the WebService and watch the Deployment go:

```bash
kubectl -n m15-l02-search delete webservice indexer
kubectl -n m15-l02-search get deploy -w
```

## Common mistakes

- **Exposing Kubernetes fields one by one.** Adding `replicas`, `resources`, `annotations`
  and `podTemplate` "for flexibility" until the abstraction is the Deployment API with a
  different name.
- **`x-kubernetes-preserve-unknown-fields` on the spec.** Every typo is silently stored, and
  every unknown field becomes something someone depends on.
- **Validating image references with a naive pattern.** A registry host can contain a port
  (`registry.example.com:5000/app:1.0`), so "contains a colon" does not mean "has a tag".
- **Rendering `replicas` next to an HPA.** The two writers fight; the symptom is a replica
  count that jumps back on every sync.
- **Generated objects with no owner.** Deleting the WebService leaves Deployments behind,
  and nobody notices until the cost report.
- **Non-deterministic output.** Rendering maps in random order or adding timestamps makes
  every GitOps diff noisy, so real changes hide in the noise.
- **NetworkPolicy that means something else.** A `from` entry with both `namespaceSelector`
  and `podSelector` is an AND; two separate entries are an OR. And an empty `from` allows
  everything.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Cloud resources as Kubernetes objects | Config Connector (KCC) | AWS Controllers for Kubernetes (ACK) |
| Multi-cloud compositions | Crossplane with the GCP providers | Crossplane with the AWS providers |
| Fleet-wide policy and config | Config Sync and Policy Controller (GKE Enterprise) | no direct equivalent; Argo CD plus Kyverno or Gatekeeper |
| Workload identity for controllers | Workload Identity Federation for GKE | EKS Pod Identity or IRSA |

KRO is developed in the open by engineers from several cloud providers and works on any
conformant cluster.

## Check yourself

1. Name the three coarse layers of a platform and one thing that belongs in each.
2. Why is a reconciling controller more robust than a pipeline that runs the same steps
   once?
3. A team asks for a `replicas` field on `WebService`. What do you offer instead, and why?
4. Your renderer runs in CI. The platform changes the default memory for `size: s`. When
   does a service that hasn't changed in months pick it up? How would a controller differ?
5. You need to rename `exposure: public` to `exposure: internet`. Outline a compatible way
   to do it.
6. What does the garbage collector need on a generated object to delete it with its
   WebService?

<details>
<summary>Answers</summary>

1. Developer interface (the WebService API, the CLI, templates); control plane
   (controllers, compositions, admission policies, the GitOps sync); infrastructure
   (clusters, networks, cloud databases, DNS).
2. It keeps converging: partial failures, drift and manual changes are corrected on the
   next reconcile, and it holds the desired state rather than a log of past steps.
3. Intent: `tier` (which maps to an HPA range and a PDB), plus autoscaling the platform
   owns. A fixed replica count would fight the HPA and leaks an implementation detail into
   400 manifests.
4. Only when its manifests are rendered again (the next commit, or a platform-triggered
   re-render of all services). A controller would reconcile every WebService to the new
   default on its next resync, which is faster and riskier: you want a staged rollout
   either way.
5. Add `internet` as a new accepted value with the same meaning, keep `public` working,
   mark it deprecated (docs plus a warning), measure who still uses it, migrate the stored
   objects, and only remove `public` in a new API version after the announced window.
6. An ownerReference to the WebService (apiVersion, kind, name, uid), with
   `controller: true` so it is the managing owner.

</details>

## Further reading

- *Effective Platform Engineering* (Oliver, Cheneweth, Chankramath, Alvarez): ch 2
  (software-defined platforms, domain boundaries, why Kubernetes), ch 7 (Kubernetes as the
  control plane, customer identity, the platform CLI), ch 8 (services vs extensions,
  operators for data, the teams and namespace APIs).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 2 (the six-plane
  component model, composability, reference architectures), ch 4 (promise theory,
  controllers and operators, Crossplane, Gateway API), ch 6 (tenancy, self-service,
  guardrails).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 2 (service
  catalogs of secure-by-default building blocks).
- CNCF TAG App Delivery, [Platforms White Paper](https://tag-app-delivery.cncf.io/whitepapers/platforms/)
  (capabilities, interfaces, the layered model).
- Kubernetes docs: [custom resources](https://kubernetes.io/docs/concepts/extend-kubernetes/api-extension/custom-resources/),
  [CRD versioning](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/),
  [garbage collection and owners](https://kubernetes.io/docs/concepts/architecture/garbage-collection/),
  [server-side apply](https://kubernetes.io/docs/reference/using-api/server-side-apply/),
  [network policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/),
  [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/).
- [Crossplane docs](https://docs.crossplane.io/): composite resources, compositions and
  composition functions. [KRO docs](https://kro.run/docs/overview).
- [Backstage docs](https://backstage.io/docs/): software catalog, software templates.
- Google Cloud: [Config Connector overview](https://cloud.google.com/config-connector/docs/overview).
