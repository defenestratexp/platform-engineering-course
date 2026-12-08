# l01 Multi-tenancy and RBAC

By the end you can design the access model for a shared cluster: choose what a tenant is,
write Roles and bindings that give each group exactly what it needs, extend roles by
aggregation, explain the `escalate`, `bind` and `impersonate` verbs and why they are
dangerous, prove an access model with `kubectl auth can-i --as`, and put the per-tenant
guardrails (quota, defaults) in place.

## Why it matters on a platform team

A large estate runs many teams on shared clusters. The platform team owns the boundary
between them, and in a regulated environment that boundary is audited: "who can read the
payment service's Secrets?" needs an answer you can prove, not a guess. Most real findings
are not exotic exploits. They are a convenient `edit` binding, a "temporary" incident
grant nobody removed, or a role that can write RBAC and therefore grant itself anything.

## Concepts

### What a tenant is, and how much isolation it needs

Kubernetes has no "tenant" object. The platform team decides what a tenant is: a team, an
application, a business unit, or an outside customer. Then it decides how far tenants
trust each other:

- **Soft multi-tenancy**: tenants are teams in one company. You guard against accidents
  and bugs: one team deleting another's Deployment, a runaway job eating the node.
- **Hard multi-tenancy**: tenants are adversaries (untrusted code, external customers).
  Everything shared (nodes, kernel, API server, DNS) is an attack path.

Isolation is a spectrum. At one end every tenant gets its own cluster: strongest isolation,
but a control plane, add-ons and upgrades per tenant. At the other end everyone shares one
cluster: cheap, but isolation is now your job. Large estates end up in between: shared
clusters for internal teams, and **separate clusters (or separate cloud projects) where a
compliance boundary demands it**, for example workloads in a higher impact level.

On a shared cluster you isolate at three layers:

| Layer | Threat | Tools |
|---|---|---|
| Control plane (the API) | a tenant reads or changes another's objects | authentication, RBAC, admission policy ([l02](../l02-admission-and-policy/)), API Priority and Fairness |
| Workload plane (nodes, network) | noisy neighbours, lateral movement, container escape | requests/limits and quota ([l04](../l04-autoscaling-and-capacity/)), NetworkPolicy ([06/l06](../../06-kubernetes-networking/l06-network-policy/)), Pod Security, dedicated node pools |
| Platform services | one tenant sees another's logs, metrics, DNS names | per-tenant log routing and metric scoping |

### The namespace is the unit, and it isolates nothing by itself

A **namespace** is a name scope in the API. Pods from different namespaces share nodes and,
by default, can talk to each other over the network. What makes a namespace a tenancy
unit is that most controls are namespace-scoped: Roles and RoleBindings, ResourceQuota,
LimitRange, NetworkPolicy, and the Pod Security labels.

Common layouts:

- **Namespace per team**: simple, but every service in the team shares one set of
  Secrets, and anyone who can read one can read all.
- **Namespace per application** (per team per app): finer grants and quotas, at the cost of
  more namespaces to onboard. A common choice on large estates.
- **Namespace per environment** (`team-dev`, `team-prod` in one cluster): discouraged. Dev
  and prod differ in who has access and what can break; put them in different clusters.

Things RBAC can't hide: any authenticated user who may list namespaces sees all their
names, and cluster-scoped objects (nodes, StorageClasses, CRDs) are shared by everyone.

### Who is asking: authentication

Every request reaches the API server's authentication step first. Kubernetes has **no User
or Group objects**. An authenticator (client certificate, OIDC token, cloud IAM webhook,
ServiceAccount token) turns the request into a username and a list of groups, which are
just strings. RBAC bindings match those strings. Some you'll meet:

| String | Meaning |
|---|---|
| `system:serviceaccount:<ns>:<name>` | the username of a ServiceAccount |
| `system:serviceaccounts`, `system:serviceaccounts:<ns>` | groups every ServiceAccount (in that namespace) belongs to |
| `system:authenticated` | every authenticated caller. Binding a role to it grants it to everyone |
| `system:masters` | a group that bypasses RBAC entirely (the kubeadm admin certificate). Never put a human in it |

On managed clusters, humans authenticate through the cloud identity (GKE: Google accounts,
with Google Groups usable as RBAC groups; EKS: IAM principals mapped by access entries).
That is the right answer for humans: no per-cluster credentials, and leavers lose access
when their corporate account is disabled.

### RBAC: four objects

The authorizer answers one question per request: may this user (with these groups) do this
**verb** on this **resource** (in this **namespace**)? RBAC is **additive only**: there are
no deny rules. Access is the union of every binding that matches the user or one of their
groups.

| Object | Scope | Holds |
|---|---|---|
| `Role` | namespaced | rules that apply in its namespace |
| `ClusterRole` | cluster | rules; usable cluster-wide, or as a template inside a namespace |
| `RoleBinding` | namespaced | subjects get a Role **or a ClusterRole**, in this namespace only |
| `ClusterRoleBinding` | cluster | subjects get a ClusterRole in every namespace and on cluster-scoped resources |

A **RoleBinding to a ClusterRole** is the workhorse of multi-tenancy: define
`tenant-developer` once as a ClusterRole, and bind it in each tenant namespace. The grant
stays inside the namespace of the binding.

A rule names API groups, resources and verbs:

```yaml
rules:
  - apiGroups: ["apps"]                  # "" is the core group (pods, services, secrets ...)
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["pods/log"]              # a subresource is its own resource for RBAC
    verbs: ["get"]
  - apiGroups: [""]
    resources: ["configmaps"]
    resourceNames: ["feature-flags"]     # only this object (not usable with list/watch/create)
    verbs: ["get", "update"]
```

Subresources matter: `pods/exec`, `pods/attach` and `pods/portforward` are separate from
`pods`, and `deployments/scale` is separate from `deployments`. A role that "can read
pods" can't exec into them unless `pods/exec` is granted (`create` on it).

### The built-in roles, and what `edit` really grants

Four ClusterRoles exist on every cluster for humans: `view`, `edit`, `admin`,
`cluster-admin`. Read them before binding anyone to one
(`kubectl describe clusterrole edit`):

- `view`: read most namespaced objects. **Excludes Secrets** (and RBAC objects).
- `edit`: `view` plus write to most objects, **including reading and writing Secrets,
  `pods/exec`, and impersonating ServiceAccounts in the namespace**. Anyone with `edit` can
  read every credential in the namespace and act as any of its ServiceAccounts.
- `admin`: `edit` plus Roles and RoleBindings inside the namespace. Meant for namespace
  owners.
- `cluster-admin`: everything, everywhere.

`edit` is fine for a sandbox. For a production tenant namespace under a "humans don't read
Secrets" control, it's a finding. Platform teams write their own tenant roles.

### Aggregated ClusterRoles

An **aggregated ClusterRole** has no hand-written rules. It has an `aggregationRule` with
label selectors, and a controller in kube-controller-manager fills its `rules` with the
union of every ClusterRole whose labels match:

```yaml
kind: ClusterRole
metadata: { name: tenant-developer }
aggregationRule:
  clusterRoleSelectors:
    - matchLabels: { rbac.example.com/aggregate-to-tenant-developer: "true" }
rules: []       # managed by the controller; your edits are overwritten
```

To add capability you create another small ClusterRole with the label. This is how the
built-in roles stay extensible: label a ClusterRole for your CRD with
`rbac.authorization.k8s.io/aggregate-to-edit: "true"` and every `edit` holder can use the
CRD. It's also a quiet failure mode: a typo in the label and the rules silently never
arrive. Check the aggregate's live `rules`, not the component files.

### Escalation prevention: `escalate`, `bind`, `impersonate`

If you could write RBAC freely you could grant yourself anything. The API server prevents
that with two checks:

- **Creating or updating a Role/ClusterRole**: allowed only if you already hold every
  permission in it (in that scope), **or** you have the `escalate` verb on roles.
- **Creating or updating a binding**: allowed only if you already hold every permission in
  the referenced role (in the binding's scope), **or** you have the `bind` verb on that role
  (optionally limited with `resourceNames`).

So `escalate` and `bind` are the "skip the check" verbs. A team lead who should be able to
add teammates to the developer role needs `create` on `rolebindings` and either already
holds the developer permissions, or `bind` on exactly that role:

```yaml
- apiGroups: ["rbac.authorization.k8s.io"]
  resources: ["clusterroles"]
  verbs: ["bind"]
  resourceNames: ["tenant-developer"]   # this role, not "*"
```

**Impersonation** lets a caller act as another identity (`kubectl --as`, `--as-group`).
It is a verb on `users`, `groups`, `serviceaccounts` (and `uids`). An `impersonate` rule
with no `resourceNames` lets the holder become anyone, `cluster-admin` holders included:
it is equivalent to the most powerful account on the cluster.

The verbs and grants to treat as privileged in every review:

| Grant | Why it's dangerous |
|---|---|
| `get`/`list`/`watch` on `secrets` | `list` and `watch` return the **contents** of every Secret, not just names |
| `create` on `pods` (or any workload) | a pod can run as any ServiceAccount in the namespace and mount any Secret there |
| `create` on `pods/exec` | a shell in any pod, with its token and mounted Secrets |
| `create` on `serviceaccounts/token` | mint a token for any ServiceAccount |
| `escalate`, `bind` | skip the escalation checks |
| `impersonate` | become someone else |
| write on `roles`/`rolebindings` (and cluster equivalents) | grant access, within the escalation rules |
| `nodes/proxy`, `certificatesigningrequests/approval` | reach the kubelet API directly; mint client certificates |

### Testing access: `kubectl auth can-i`

`kubectl auth can-i <verb> <resource>` asks the API server (a `SelfSubjectAccessReview`).
With `--as` and `--as-group` (which need `impersonate` rights, which a cluster admin has)
it asks about someone else:

```bash
kubectl auth can-i list secrets -n payments --as=pat --as-group=payments-devs
kubectl auth can-i --list -n payments --as=pat --as-group=payments-devs   # everything they can do
kubectl auth can-i get pods --as=system:serviceaccount:payments:api -n payments
```

It prints `yes` or `no` and exits 0 or 1. An access model is a matrix of these: required
allows **and** required denies. Write both: a model tested only for allows passes with
`cluster-admin`.

### ServiceAccounts and their tokens, briefly

Workloads authenticate as **ServiceAccounts**. Since Kubernetes 1.22 a pod gets a
**bound, projected token**: the kubelet requests it from the TokenRequest API, it expires
(an hour by default, refreshed automatically), it names an **audience**, and it becomes
invalid when the pod is deleted. Since 1.24, long-lived token Secrets are no longer
created automatically. Turn the token off where a pod never calls the API
(`automountServiceAccountToken: false`), and give each workload its own ServiceAccount so
a grant to one isn't a grant to all. You can mint a short-lived token for testing with
`kubectl create token <sa> --duration=10m`. Drill [b11](../drills/b11-k8s-sa-token-overreach/)
works this from the attacker's side, and [09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/)
uses the same tokens to reach cloud IAM.

### The sudo pattern for operators

Binding on-call engineers directly to `cluster-admin` means one wrong kubeconfig context
can delete production. A safer pattern:

1. The on-call group gets read-only access (`view`, plus a few cluster-scoped reads like
   nodes). No Secrets.
2. A separate user name, say `breakglass`, holds the powerful role. Nobody logs in as it.
3. The on-call group gets `impersonate` on `users` with `resourceNames: ["breakglass"]`.

Day to day, on-call can look at everything and change nothing. To act, they run
`kubectl --as=breakglass ...` on purpose, and the audit log records both the real user and
the impersonated one. In a regulated environment, the break-glass grant is usually
time-limited and alerts when used.

### Per-tenant guardrails: quota and defaults

Every tenant namespace also gets resource guardrails, applied at admission
([05/l02](../../05-kubernetes-core/l02-resources-qos/) covers the mechanics):

- A **ResourceQuota** caps totals: CPU and memory requests and limits, `pods`, and object
  counts such as `services.loadbalancers` (each one is a cloud load balancer and a bill),
  `services.nodeports`, and `count/<resource>.<group>` for anything else. Quotas can be
  **scoped** to priority classes or QoS ([l04](../l04-autoscaling-and-capacity/)).
- A **LimitRange** fills in default requests and limits for containers that state none,
  so a quota on CPU or memory doesn't reject every pod that forgot them.

Both are per namespace. A quota across a team's several namespaces needs extra tooling.

### Onboarding as a bundle, and beyond a flat namespace

A tenant is onboarded with the same bundle every time: namespace with labels, RoleBindings
for its groups, ResourceQuota, LimitRange, default-deny NetworkPolicy, Pod Security labels.
Hand-made bundles drift, so platforms generate them: a Helm chart or Kustomize base applied
by GitOps (Argo CD `AppProject`s also restrict which namespaces and kinds a team may deploy
to), or a controller that reconciles a `Tenant` custom resource into the bundle and puts
back anything a tenant deletes. Projects such as the Hierarchical Namespace Controller and
Capsule add parent/child namespaces whose policies propagate downwards; virtual-cluster
tools give each tenant its own API server on shared nodes, for when tenants need CRDs or
cluster-scoped objects of their own.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l01-try
```

**1. A tenant role, bound in a namespace.**

```bash
kubectl create clusterrole try-tenant-dev --verb=get,list,watch,create,update,patch,delete \
  --resource=deployments.apps,services,configmaps
kubectl -n l01-try create rolebinding devs --clusterrole=try-tenant-dev --group=try-devs
kubectl auth can-i create deployments -n l01-try --as=ana --as-group=try-devs   # yes
kubectl auth can-i create deployments -n default --as=ana --as-group=try-devs   # no: the binding is in l01-try
kubectl auth can-i get secrets -n l01-try --as=ana --as-group=try-devs          # no
kubectl auth can-i --list -n l01-try --as=ana --as-group=try-devs
```

**2. What `edit` gives away.**

```bash
kubectl -n l01-try create rolebinding editors --clusterrole=edit --group=try-editors
for a in "list secrets" "create pods/exec" "impersonate serviceaccounts"; do
  printf '%-30s ' "$a"; kubectl auth can-i $a -n l01-try --as=bo --as-group=try-editors
done
```

All three say `yes`.

**3. Aggregation.** Make an aggregate, then add a piece by label:

```bash
kubectl apply -f - <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: { name: try-aggregate }
aggregationRule:
  clusterRoleSelectors:
    - matchLabels: { try.example.com/aggregate: "true" }
rules: []
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: try-piece-hpa
  labels: { try.example.com/aggregate: "true" }
rules:
  - apiGroups: ["autoscaling"]
    resources: ["horizontalpodautoscalers"]
    verbs: ["get", "list"]
EOF
kubectl get clusterrole try-aggregate -o jsonpath='{.rules}{"\n"}'
```

The aggregate now holds the HPA rule, written there by the controller.

**4. The escalation check.** Give a user write on RoleBindings and nothing else, then try
to bind `admin`:

```bash
kubectl create clusterrole try-rb-writer --verb=create,delete --resource=rolebindings.rbac.authorization.k8s.io
kubectl -n l01-try create rolebinding lead-rb --clusterrole=try-rb-writer --user=lee
kubectl -n l01-try create rolebinding grab --clusterrole=admin --user=lee --as=lee --dry-run=server
```

Expect `forbidden: user "lee" ... is attempting to grant RBAC permissions not currently
held`. Now let `lee` bind just the tenant role:

```bash
kubectl create clusterrole try-bind-dev --verb=bind --resource=clusterroles.rbac.authorization.k8s.io \
  --resource-name=try-tenant-dev
kubectl -n l01-try create rolebinding lead-bind --clusterrole=try-bind-dev --user=lee
kubectl -n l01-try create rolebinding add-dev --clusterrole=try-tenant-dev --group=new-hire \
  --as=lee --dry-run=server                                           # allowed
kubectl -n l01-try create rolebinding grab --clusterrole=admin --user=lee --as=lee --dry-run=server  # still forbidden
```

**5. Impersonation with `resourceNames`.**

```bash
kubectl create clusterrole try-sudo --verb=impersonate --resource=users --resource-name=try-breakglass
kubectl create clusterrolebinding try-sudo --clusterrole=try-sudo --group=try-oncall
kubectl auth can-i impersonate users/try-breakglass --as=olu --as-group=try-oncall   # yes
kubectl auth can-i impersonate users/admin --as=olu --as-group=try-oncall            # no
```

**Clean up** (the cluster-scoped objects too):

```bash
kubectl delete namespace l01-try
kubectl delete clusterrole try-tenant-dev try-aggregate try-piece-hpa try-rb-writer try-bind-dev try-sudo
kubectl delete clusterrolebinding try-sudo
```

## Common mistakes

- **Binding tenants to `edit`.** It includes Secrets, `pods/exec` and ServiceAccount
  impersonation. `kubectl auth can-i --list` shows it in seconds.
- **A ClusterRoleBinding where a RoleBinding was meant.** The grant now covers every
  namespace, `kube-system` included.
- **Granting `list` on Secrets "just to see the names".** `list` returns the data.
- **`impersonate`, `bind` or `escalate` with no `resourceNames`.** Each is a path to
  everything.
- **Group name typos.** Bindings match strings; a binding to `search-dev` when the IdP sends
  `search-devs` fails silently: the users just get `forbidden`.
- **Editing a binding's `roleRef`.** It's immutable: `kubectl apply` fails with
  `cannot change roleRef`. Delete and recreate the binding.
- **Removing a binding from a file and re-applying.** `kubectl apply -f` never deletes; the
  binding stays live until you delete it (or use pruning in your GitOps tool).
- **"Temporary" incident grants.** Give them an owner and an expiry, or they live forever.
- **Testing only allows.** A matrix without denies passes with `cluster-admin`.

## AWS ↔ GCP

| Need | GKE | EKS |
|---|---|---|
| Humans authenticate | Google identity via `gke-gcloud-auth-plugin`; optionally an external OIDC provider through GKE Identity Service | IAM principals via the `aws eks get-token` exec plugin |
| Map cloud identities to RBAC subjects | Google Groups for RBAC (the cluster's security group setting), so `--group` subjects are Google Group emails | EKS access entries (the older `aws-auth` ConfigMap is deprecated) mapping IAM principals to usernames and groups |
| Coarse access outside RBAC | IAM roles such as `roles/container.developer`, additive with RBAC: a broad IAM role overrides careful RBAC | EKS access policies attached to access entries |
| Per-tenant scoping across many clusters | fleet team scopes and fleet namespaces | per-cluster access entries, usually generated by Terraform |

In both, IAM and RBAC are evaluated together and a "yes" from either is enough, so audit
both. Under a compliance regime, disable legacy client certificates and static credentials
on the cluster so the cloud identity is the only way in.

## Check yourself

1. A RoleBinding in namespace `a` references the ClusterRole `view`. Can its subjects list
   pods in namespace `b`? Can they list nodes?
2. Why is `create` on `pods` treated as sensitive, even with no access to Secrets?
3. A lead holds the `tenant-dev` permissions in `payments` and `create` on RoleBindings
   there, but no `bind` anywhere. Can they bind `tenant-dev` to a new hire in `payments`?
   Can they bind `admin`?
4. You add a ClusterRole for a new CRD with the label
   `rbac.authorization.k8s.io/aggregate-to-view: "true"`. What changes, and for whom?
5. Your access matrix tests ten allows and passes. What is missing, and what could pass it?
6. What does the audit log show when an on-call engineer runs
   `kubectl --as=breakglass delete pod x`?

<details>
<summary>Answers</summary>

1. No to both. A RoleBinding grants only within its own namespace, even when it references a
   ClusterRole, and it never grants cluster-scoped resources such as nodes.
2. A pod can run as any ServiceAccount in the namespace and mount any Secret or ConfigMap
   there, so pod creation is a path to every identity and credential in the namespace.
3. Yes: they already hold every permission in `tenant-dev` in `payments`, so the escalation
   check passes. No for `admin`: they don't hold its permissions and have no `bind` on it.
4. The controller adds the new rules to the aggregated `view` ClusterRole, so everyone bound
   to `view` (and to `edit` and `admin`, which include it) can now read the CRD's objects.
5. Required denies. Without them, a model that grants far too much, up to `cluster-admin`,
   passes every check.
6. The authenticated user (the engineer) and the impersonated user (`breakglass`) on the
   same event, with the verb, resource and response. Both identities are recorded.

</details>

## Practice more

- [drills/b5-k8s-forbidden](../drills/b5-k8s-forbidden/): a bot gets 403 after a
  namespace move.
- [drills/b11-k8s-sa-token-overreach](../drills/b11-k8s-sa-token-overreach/): what a
  ServiceAccount's grants hand an attacker.

## The challenge

[challenge/README.md](challenge/README.md): an access review of two tenants on a shared
cluster. Over-broad and broken RBAC, a lingering incident grant, a leaky on-call role and a
break-glass identity that is too strong. Fix it to an access model that `verify.sh` tests
allow by allow and deny by deny.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 12 "Multitenancy" and
  ch. 10 "Identity" (the impersonation pattern, ServiceAccount tokens).
- Kubernetes docs:
  [Using RBAC authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/),
  [RBAC good practices](https://kubernetes.io/docs/concepts/security/rbac-good-practices/),
  [Authenticating](https://kubernetes.io/docs/reference/access-authn-authz/authentication/)
  (including user impersonation),
  [Service accounts](https://kubernetes.io/docs/concepts/security/service-accounts/),
  [Multi-tenancy](https://kubernetes.io/docs/concepts/security/multi-tenancy/),
  [Resource quotas](https://kubernetes.io/docs/concepts/policy/resource-quotas/),
  [API Priority and Fairness](https://kubernetes.io/docs/concepts/cluster-administration/flow-control/).
- GKE: [Role-based access control](https://cloud.google.com/kubernetes-engine/docs/how-to/role-based-access-control)
  (Google Groups for RBAC). EKS:
  [Grant IAM users access with access entries](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html).
