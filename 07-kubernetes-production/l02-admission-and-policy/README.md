# l02 Admission control and policy

By the end you can trace a request through the admission chain, write
ValidatingAdmissionPolicies in CEL with bindings, parameters and the Deny/Warn/Audit
actions, explain what a mutating policy or webhook changes and what a broken webhook can
take down, set Pod Security Admission levels on a namespace, and place Gatekeeper, Kyverno,
GKE Policy Controller and Binary Authorization on the same map.

## Why it matters on a platform team

RBAC decides **who** may create a Deployment. It can't say anything about **what** is in it:
`:latest` images, a `hostPath` mount of the node's disk, no resource limits, an image from
a registry nobody scans. Admission policy is where a platform team turns "every workload
must ..." from a wiki page into something the API server enforces, and in a compliance
regime it is also evidence: the auditor asks how you know no privileged pod runs, and the
answer is a policy, its audit results, and its history in Git.

## Concepts

### The request path

Every write to the API server goes through the same stages, in order:

```
authentication -> authorization (RBAC) -> mutating admission -> schema validation
    -> validating admission -> persisted to etcd
```

- **Mutating admission** may change the object: fill defaults, inject a sidecar, add
  labels. Mutators run before schema validation, so they can add required fields.
- **Validating admission** may only accept or reject. It sees the final object, after
  every mutation. One rejection is enough to fail the request.

Admission runs on create, update, delete and connect (e.g. `pods/exec`), as selected by
each controller. It does **not** run on reads, and it does not re-check objects already
stored: tightening a policy doesn't touch running workloads until they are next updated.

Admission also runs on **server-side dry runs** (`kubectl apply --dry-run=server`). That
is how you test a policy without creating anything, and how a CI pipeline can check
rendered manifests against the live policy set.

### Who does admission

Three kinds of thing, from most built-in to least:

1. **Compiled-in admission plugins** in kube-apiserver, switched on by flags:
   `NamespaceLifecycle`, `LimitRanger`, `ServiceAccount`, `ResourceQuota`,
   `PodSecurity`, and others. On a managed cluster you can't change the flags.
2. **Admission policies** declared as API objects and evaluated **inside** the API
   server, written in CEL (Common Expression Language): `ValidatingAdmissionPolicy` and
   `MutatingAdmissionPolicy`. No extra process, no network hop.
3. **Admission webhooks**: the API server calls an HTTPS service you run, described by a
   `ValidatingWebhookConfiguration` or `MutatingWebhookConfiguration`. Any language, any
   logic, any external lookup, and every risk of a network service on the request path.
   Gatekeeper and Kyverno are webhooks.

### ValidatingAdmissionPolicy

`ValidatingAdmissionPolicy` (VAP) is stable since Kubernetes 1.30 and on by default
(`admissionregistration.k8s.io/v1`). It comes in two objects:

- The **policy** says what to match and what must be true.
- The **binding** says where it applies, with which parameters, and what to do on failure.

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata: { name: replica-ceiling }
spec:
  failurePolicy: Fail                    # what to do if the CEL itself errors
  matchConstraints:
    resourceRules:
      - apiGroups: ["apps"]
        apiVersions: ["v1"]
        operations: ["CREATE", "UPDATE"]
        resources: ["deployments"]
  validations:
    - expression: "object.spec.replicas <= 20"
      messageExpression: "'replicas must be at most 20, got ' + string(object.spec.replicas)"
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata: { name: replica-ceiling }
spec:
  policyName: replica-ceiling
  validationActions: ["Deny"]
  matchResources:
    namespaceSelector:
      matchLabels: { tenant: "true" }
```

What each part does:

- `matchConstraints` is the outer limit: the policy is never evaluated for anything else.
  `matchConditions` (CEL expressions that must all be true) narrow it further, for example
  "skip requests from the platform's own controllers".
- `validations` are CEL expressions that must evaluate to `true`. In them you can use
  `object` (the incoming object; `null` on DELETE), `oldObject` (on UPDATE), `request`
  (user, operation, dry run ...), `params`, `namespaceObject`, `variables`, and
  `authorizer` (ask RBAC questions from inside a policy).
- `variables` are named sub-expressions, evaluated lazily and reusable across
  validations. They keep long policies readable.
- `message` is fixed text; `messageExpression` builds it in CEL. Put enough in the message
  that the person blocked can fix it without asking you.
- In the binding, `matchResources` narrows by `namespaceSelector`, `objectSelector`,
  `resourceRules` and `excludeResourceRules`. **A binding with no `namespaceSelector`
  applies to every namespace, `kube-system` included.**

`validationActions` are the enforcement switch:

| Action | Effect when a validation fails |
|---|---|
| `Deny` | the request is rejected with the message |
| `Warn` | the request succeeds; the client gets an HTTP warning (`kubectl` prints `Warning: ...`) |
| `Audit` | the request succeeds; the failure is recorded as an annotation on the API audit event |

`Warn` and `Audit` together are how you roll a rule out: publish it as a warning, watch
the audit results, fix the stragglers, then switch to `Deny`. `Deny` and `Warn` together
are refused (they'd report the same failure twice).

### Parameters

Hard-coding "allowed registries" into CEL means a policy change every time the list
changes. A **parameter** separates the rule from its data. The policy declares a
`paramKind` (any kind: a ConfigMap or a CRD of your own), and the binding's `paramRef`
points at the object:

```yaml
# policy
spec:
  paramKind: { apiVersion: v1, kind: ConfigMap }
  validations:
    - expression: "object.spec.replicas <= int(params.data.maxReplicas)"
---
# binding
spec:
  paramRef:
    name: replica-limits
    namespace: platform-config
    parameterNotFoundAction: Deny      # or Allow: what if the ConfigMap is missing?
```

`paramRef` can also use a `selector`, in which case the policy is evaluated once per
matching parameter object. One policy with several bindings, each with different
parameters and selectors, gives you "same rule, different limits per environment".
Remember that whoever can edit the parameter can change the policy: protect it with RBAC.

### Writing CEL that works on several kinds

A policy that matches both Pods and Deployments sees two different shapes: a Pod's spec is
at `object.spec`, a Deployment's at `object.spec.template.spec`. A variable can pick one:

```yaml
variables:
  - name: podSpec
    expression: "object.kind == 'Pod' ? object.spec : object.spec.template.spec"
```

CEL short-circuits, so the Deployment branch never runs for a Pod. Two habits that save
time:

- **Use `has()` before optional fields.** `object.spec.volumes.all(...)` errors when a pod
  has no volumes; `!has(object.spec.volumes) || object.spec.volumes.all(...)` doesn't.
- **Read `.status.typeChecking`.** After you create a policy, the API server type-checks
  every expression against the schema of each matched kind and lists problems there.
  Some warnings are expected (a Pod has no `spec.template`, though your ternary never
  goes there); others are real typos that would otherwise only show up as a runtime
  error, which `failurePolicy: Fail` turns into a rejection.

String functions (`startsWith`, `endsWith`, `contains`, `matches` for regular expressions,
`split`, `trim`, `join`) and list macros (`all`, `exists`, `exists_one`, `map`, `filter`)
cover most policy needs.

### Why policies must cover the controllers' output

If a rule only matches Deployments, someone can create a bare Pod, or a Job, or a
StatefulSet. If it only matches Pods, a bad Deployment is accepted and then its
ReplicaSet fails to create pods, which shows up as a Deployment stuck at 0 ready with
`FailedCreate` events on the ReplicaSet, not as an error to the person who applied it.
A robust set matches **Pods** (nothing gets past) **and** the common workload kinds (the
user gets the error at apply time).

### Mutating policies and webhooks

`MutatingAdmissionPolicy` is the CEL equivalent for mutation: it returns an apply
configuration or a JSON patch that the API server merges into the object (default labels,
an injected sidecar, a `securityContext`). It became stable and on by default in
Kubernetes 1.36; on earlier versions it is an alpha or beta API that is off unless the
cluster enables it. Check with `kubectl api-resources | grep -i mutatingadmissionpolicies`.
The challenge uses validation only, so it runs on practice clusters older than 1.36 too.

Mutators run in no guaranteed order and may run more than once
(`reinvocationPolicy: IfNeeded`), so a mutation must be **idempotent**: adding a sidecar
must check that it isn't there already. Mutations also surprise people: the stored object
is not what they applied. Prefer validation that tells users what to write, and mutate
only for things users shouldn't have to think about.

### Webhooks: power, and the outage they can cause

A webhook configuration lists `rules` (operations, groups, versions, resources), selectors
(`namespaceSelector`, `objectSelector`, `matchConditions`), a `clientConfig` (a Service or
URL plus the CA bundle that signs its certificate), and three settings that decide how
it fails:

| Field | Meaning | Production advice |
|---|---|---|
| `failurePolicy` | `Fail`: if the webhook can't be reached or errors, reject the request. `Ignore`: let it through | `Fail` for security controls, then make the webhook highly available |
| `timeoutSeconds` | 1-30, default 10. Every matching write waits up to this long | keep it short (a few seconds) |
| `sideEffects` | `None` or `NoneOnDryRun`; anything else makes dry runs fail | declare honestly |

The classic incident: a fail-closed webhook whose pods are down (a bad rollout, a node
drain, an expired serving certificate). Every matching write now fails, possibly including
the writes that would bring the webhook back. To make that survivable:

- **Exclude** `kube-system` and the webhook's own namespace with `namespaceSelector`.
- Run at least two replicas, with a PodDisruptionBudget and anti-affinity.
- Match only what you need. A webhook on `*/*` sees every lease renewal and event.
- Monitor the API server's webhook metrics (`apiserver_admission_webhook_rejection_count`,
  latency histograms) and alert on rising errors.

On private GKE clusters, the control plane reaches a webhook over a firewall that by
default only allows ports 443 and 10250 to nodes; a webhook on another port times out
until you add a rule. Built-in CEL policies avoid all of this, which is why platform teams
now reach for VAP first and keep webhooks for what CEL can't do (external lookups,
image signature checks, complex cross-object rules).

### Pod Security Admission

Pod Security Admission (PSA) is a built-in plugin that checks pods against the three Pod
Security Standards:

| Level | Allows |
|---|---|
| `privileged` | anything |
| `baseline` | blocks known privilege escalations: privileged containers, host namespaces, `hostPath`, most added capabilities, host ports |
| `restricted` | baseline plus hardening: run as non-root, drop all capabilities, `allowPrivilegeEscalation: false`, a seccomp profile, limited volume types |

You turn it on per namespace with labels, one per mode:

```bash
kubectl label namespace payments \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/enforce-version=v1.35 \
  pod-security.kubernetes.io/warn=restricted \
  pod-security.kubernetes.io/audit=restricted
```

`enforce` rejects violating **pods**; `warn` and `audit` also check workload templates
(Deployments, Jobs ...), so you get a warning at apply time even though only pods are
blocked. Pinning `enforce-version` keeps a cluster upgrade from tightening the rules
under you. Whoever can label a namespace can loosen it, so namespace labels must be
platform-owned (RBAC, or a policy on Namespace updates). PSA is coarse by design: for
"restricted, except this one capability for this one agent", you need a policy of your
own. Drill [b10](../drills/b10-k8s-restricted-namespace/) is a PSA break/fix.

### Policy engines: Gatekeeper and Kyverno

Both run as admission webhooks plus a background audit controller, and both predate VAP.

- **Gatekeeper** (built on Open Policy Agent): a `ConstraintTemplate` holds the rule in
  **Rego** and generates a new constraint kind; each **constraint** applies it with `match`
  and `parameters`. `enforcementAction` is `deny`, `warn` or `dryrun`. Its **audit**
  re-checks existing objects on a schedule and writes violations into each constraint's
  status: the answer to "what already running breaks this rule?", which admission alone
  can't give. It also mutates and can sync other objects for cross-object rules.
- **Kyverno**: policies as YAML resources (`ClusterPolicy`), with `validate`, `mutate`,
  `generate` (create default NetworkPolicies or quotas for every new namespace) and
  `verifyImages` (check signatures and attestations). Recent releases also offer CEL-based
  policy types aligned with VAP.

**GKE Policy Controller** is Google's managed Gatekeeper, with prebuilt policy bundles
(Pod Security Standards, CIS benchmark, and NIST SP 800-53 and similar control sets used
in FedRAMP-style compliance work) and a dashboard of violations across a fleet. On EKS you
install Gatekeeper or Kyverno yourself.

A sensible split on a large estate: VAP for simple, high-volume structural rules (no
webhook to keep alive); Policy Controller/Gatekeeper where you want the audit view and
compliance bundles; signature verification at admission for supply chain.

### Image provenance: Binary Authorization

"Only allowed registries" is a weak control: anyone who can push to the registry can ship
anything. **Binary Authorization** on GKE enforces at admission that an image carries
**attestations** (signatures made by your build pipeline after tests, scans or reviews)
from attestors you trust, per cluster or namespace, with dry-run and break-glass modes and
audit logging. Kyverno `verifyImages` or the Sigstore policy-controller do the same with
cosign signatures on any cluster. Module 11 covers signing; the admission side is what
makes signing mean something.

### Rolling out policy without breaking tenants

1. Write the rule; test it with server dry runs against known-good and known-bad
   manifests (keep them in Git next to the policy, and run them in CI).
2. Bind it with `Warn` and `Audit` across the fleet. Collect violations.
3. Fix or exempt (with an owner and an expiry) each violation.
4. Switch the binding to `Deny`, environment by environment, dev first.
5. Keep policy in Git and deploy it like code: it can take production down like code.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l02-try
kubectl label namespace l02-try l02-try=enforced
```

**1. A policy with a parameter.**

```bash
kubectl -n l02-try create configmap replica-limits --from-literal=max=3
kubectl apply -f - <<'EOF'
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata: { name: try-replica-ceiling }
spec:
  failurePolicy: Fail
  paramKind: { apiVersion: v1, kind: ConfigMap }
  matchConstraints:
    resourceRules:
      - apiGroups: ["apps"]
        apiVersions: ["v1"]
        operations: ["CREATE", "UPDATE"]
        resources: ["deployments"]
  validations:
    - expression: "object.spec.replicas <= int(params.data.max)"
      messageExpression: "'at most ' + params.data.max + ' replicas, got ' + string(object.spec.replicas)"
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata: { name: try-replica-ceiling }
spec:
  policyName: try-replica-ceiling
  validationActions: ["Warn"]
  paramRef: { name: replica-limits, namespace: l02-try, parameterNotFoundAction: Deny }
  matchResources:
    namespaceSelector:
      matchLabels: { l02-try: enforced }
EOF
sleep 5     # new and changed policies take a few seconds to load
kubectl -n l02-try create deployment big --image=busybox:1.36.1 --replicas=5 --dry-run=server -- sleep 1
```

Expect `Warning: Validation failed for ValidatingAdmissionPolicy 'try-replica-ceiling'
... at most 3 replicas, got 5`, and the dry run still succeeds.

**2. Switch to Deny, then change the parameter.**

```bash
kubectl patch validatingadmissionpolicybinding try-replica-ceiling --type merge \
  -p '{"spec":{"validationActions":["Deny"]}}'
sleep 5
kubectl -n l02-try create deployment big --image=busybox:1.36.1 --replicas=5 --dry-run=server -- sleep 1
kubectl -n l02-try patch configmap replica-limits --type merge -p '{"data":{"max":"10"}}'
sleep 5
kubectl -n l02-try create deployment big --image=busybox:1.36.1 --replicas=5 --dry-run=server -- sleep 1
```

Denied, then allowed, without touching the policy. If a result looks stale, wait a few
seconds and run it again: the API server picks up policy, binding and parameter changes
from its watch cache, not instantly.

**3. Scope.** The same request in a namespace without the label is not checked:

```bash
kubectl create namespace l02-try-other
kubectl -n l02-try-other create deployment big --image=busybox:1.36.1 --replicas=50 --dry-run=server -- sleep 1
```

**4. Type checking.** Add a typo and read the status:

```bash
kubectl patch validatingadmissionpolicy try-replica-ceiling --type json \
  -p '[{"op":"replace","path":"/spec/validations/0/expression","value":"object.spec.replica <= int(params.data.max)"}]'
kubectl get validatingadmissionpolicy try-replica-ceiling -o jsonpath='{.status.typeChecking}{"\n"}'
```

Expect `undefined field 'replica'`.

**5. Pod Security Admission, in warn mode.**

```bash
kubectl label namespace l02-try-other pod-security.kubernetes.io/warn=restricted
kubectl -n l02-try-other create deployment web --image=busybox:1.36.1 --dry-run=server -- sleep 1
```

The warning lists every `restricted` rule the template breaks (allowPrivilegeEscalation,
capabilities, runAsNonRoot, seccompProfile).

**Clean up:**

```bash
kubectl delete validatingadmissionpolicybinding try-replica-ceiling
kubectl delete validatingadmissionpolicy try-replica-ceiling
kubectl delete namespace l02-try l02-try-other
```

## Common mistakes

- **A binding without a `namespaceSelector`.** The policy now applies to the whole
  cluster, system namespaces included. Exclude them explicitly.
- **A policy created, no binding.** A policy does nothing until something binds it.
- **`validationActions: [Warn]` left in place.** It looks enforced in Git and enforces
  nothing.
- **Matching only CREATE.** An `UPDATE` changes the image to `:latest` and nobody objects.
- **Matching only Deployments, or only Pods.** See "Why policies must cover the
  controllers' output".
- **Field access without `has()`.** `no such key: volumes`, which `failurePolicy: Fail`
  turns into a rejection of perfectly valid objects.
- **Prefix checks without the slash.** `startsWith('registry.example.com')` also accepts
  `registry.example.com.attacker.test/...`.
- **A fail-closed webhook on everything, with one replica.** The first node drain becomes
  a cluster outage.
- **`no params found` for a parameter that plainly exists.** Check the binding's
  `paramRef` name and namespace first. If they're right and a brand-new policy can't see
  a brand-new parameter either, the API server's parameter cache is stuck; on the k3d
  practice cluster this has been seen after parameterised policies were deleted, and a
  control-plane restart (`k3d cluster stop practice && k3d cluster start practice`)
  clears it.
- **Exemptions by namespace label that tenants can set.** If a tenant can label their
  namespace `exempt=true`, the policy is optional.

## AWS ↔ GCP

| Need | GKE | EKS |
|---|---|---|
| CEL policies (VAP) | built in (version-dependent, as upstream) | built in |
| Pod Security Standards | Pod Security Admission labels; also a Policy Controller bundle | Pod Security Admission labels |
| Managed policy engine with audit and compliance bundles | Policy Controller (managed Gatekeeper) | none managed: install Gatekeeper or Kyverno |
| Image provenance at admission | Binary Authorization (attestations) | Kyverno `verifyImages`, Sigstore policy-controller, or a vendor product |
| Webhook reachability | private clusters: firewall rule from the control-plane range to the webhook port | control plane reaches pods through the cluster's ENIs; security groups must allow it |

## Check yourself

1. A validating webhook and a mutating webhook both match a pod create. Which runs first,
   and which sees the other's result?
2. Your VAP matches Pods only. A developer applies a Deployment that breaks the rule. What
   do they see, and where does the error actually appear?
3. What's the difference between `failurePolicy` on a VAP and `validationActions` on its
   binding?
4. You need to roll out "every container has a readiness probe" to 400 services without
   breaking anyone. Describe the steps.
5. A fail-closed webhook's only pod is on a node that's being drained. What happens to new
   pods cluster-wide, and what three settings would have prevented it?
6. Why is "images only from our registry" weaker than Binary Authorization?

<details>
<summary>Answers</summary>

1. The mutating webhook runs first; validation runs after mutation (and schema validation),
   so the validating webhook sees the mutated object.
2. The Deployment is accepted. Its ReplicaSet then fails to create pods: `FailedCreate`
   events on the ReplicaSet carry the policy message, and the Deployment sits at 0 ready.
   The developer sees no error unless they look there.
3. `failurePolicy` handles the policy itself failing to evaluate (a CEL runtime error, a
   misconfiguration). `validationActions` decides what happens when it evaluates cleanly
   to `false`: Deny, Warn, Audit.
4. Write the policy, test it with dry runs in CI, bind it with Warn + Audit everywhere,
   collect and fix violations (exempt with owners and expiries where needed), then switch
   to Deny environment by environment.
5. Every write the webhook matches is rejected (it can't be reached), quite possibly
   including the webhook's replacement pod. Exclude the webhook's own namespace and
   `kube-system` with a `namespaceSelector`, run several replicas with a PDB, and keep
   `timeoutSeconds` short (or match far fewer resources).
6. A registry prefix says where an image is stored, not who built it or whether it passed
   the pipeline. Anyone who can push there can ship anything. An attestation proves a
   specific trusted step signed that exact digest.

</details>

## Practice more

- [drills/b10-k8s-restricted-namespace](../drills/b10-k8s-restricted-namespace/): a
  workload that vanishes under a `restricted` namespace baseline.
- [drills/b6-k8s-hardening-timeouts](../drills/b6-k8s-hardening-timeouts/): a hardening
  change (NetworkPolicy) that broke traffic.

## The challenge

[challenge/README.md](challenge/README.md): enforce five workload rules and roll out a
sixth as a warning, with built-in ValidatingAdmissionPolicy only: parameters, an exempt
system namespace, and Pods and Deployments on create and update.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 8 "Admission Control"
  (webhooks, Gatekeeper; written before CEL policies and Pod Security Admission existed),
  and ch. 12 "Multitenancy".
- Kubernetes docs:
  [Admission control](https://kubernetes.io/docs/reference/access-authn-authz/admission-controllers/),
  [Validating Admission Policy](https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/),
  [Mutating Admission Policy](https://kubernetes.io/docs/reference/access-authn-authz/mutating-admission-policy/),
  [Dynamic admission control (webhooks)](https://kubernetes.io/docs/reference/access-authn-authz/extensible-admission-controllers/),
  [CEL in Kubernetes](https://kubernetes.io/docs/reference/using-api/cel/),
  [Pod Security Admission](https://kubernetes.io/docs/concepts/security/pod-security-admission/),
  [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/).
- Gatekeeper: <https://open-policy-agent.github.io/gatekeeper/> · Kyverno: <https://kyverno.io/docs/>
- GKE: [Policy Controller](https://cloud.google.com/kubernetes-engine/enterprise/policy-controller/docs/overview),
  [Binary Authorization](https://cloud.google.com/binary-authorization/docs/overview).
