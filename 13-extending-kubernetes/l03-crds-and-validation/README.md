# l03 CustomResourceDefinitions: designing and validating a platform API

By the end you can design a custom resource the way the built-in ones are designed (spec
and status, conditions, generation), write a CRD whose schema rejects bad input with clear
messages, fills in defaults, protects immutable fields with CEL transition rules, and
prints useful columns, and you know when a CRD is the wrong tool.

## Why it matters on a platform team

A platform team's product is often an API: "create a `TenantNamespace` and you get a
namespace with quota, network policy and access set up". If the API accepts nonsense,
every mistake becomes a support ticket or, worse, a controller doing something strange
at 3am. Validation in the CRD catches it at `kubectl apply` time, in the user's terminal,
with a message they can act on, and keeps your controller's code for the cases that
need it. A CRD is also a contract you'll live with for years: names, scope and shape are
hard to change once tenants depend on them.

## Concepts

### What a CRD is, and what it isn't

A **CustomResourceDefinition** is an ordinary API object (group
`apiextensions.k8s.io`) that teaches the API server a new resource. Apply one, and within
a second or two the server answers at a new URL, stores objects of the new kind in etcd,
and gives them everything built-in kinds get: `kubectl get`, watches, RBAC, labels,
owner references, garbage collection, server-side apply, admission. The objects are
**custom resources** (CRs).

Inside `kube-apiserver`, requests are routed in order: built-in groups first, then
aggregated API servers (below), and finally the **apiextensions-apiserver**, which serves
every CRD.

A CRD is **only storage and validation**. Nothing happens when you create a CR unless a
controller watches it ([l04](../l04-operators-controller-runtime/)). A CRD without a
controller is a silent no-op: users create objects and nothing occurs.

**Deleting a CRD deletes every object of that kind**, in every namespace, immediately.
Treat CRDs like database schemas: separate them from the apps that use them, and be very
careful with GitOps tools that prune.

The heavyweight alternative is an **aggregated API server**: your own HTTP server,
registered with an `APIService`, that the main API server proxies a group to. It can use
any storage (metrics-server keeps its data in memory), custom verbs and subresources, and
protobuf, at the cost of writing and operating an API server. *Programming Kubernetes*
(ch. 8) lists reasons to outgrow CRDs; since it was written, CRDs gained schema defaults,
CEL validation, conversion webhooks and ratcheting, and most of those reasons are gone.
Reach for aggregation only when the data doesn't belong in etcd.

### Anatomy of a CRD

```yaml
apiVersion: apiextensions.k8s.io/v1       # v1beta1 (in older books) was removed in 1.22
kind: CustomResourceDefinition
metadata:
  name: backups.storage.example.com       # must be exactly <plural>.<group>
spec:
  group: storage.example.com              # a DNS name you control
  scope: Namespaced                       # or Cluster
  names:
    kind: Backup                          # the type, CamelCase
    listKind: BackupList
    plural: backups                       # the URL name
    singular: backup
    shortNames: [bk]                      # kubectl get bk
    categories: [storage]                 # kubectl get storage
  versions:
  - name: v1alpha1
    served: true                          # reachable on the API
    storage: true                         # the one version written to etcd
    schema:
      openAPIV3Schema: {...}              # required, per version
    subresources: {...}                   # optional: status, scale
    additionalPrinterColumns: [...]       # optional
```

After you apply it, the server reports in the CRD's `status`: `NamesAccepted` (the names
don't clash with anything else) and `Established` (it is serving). Scripts and CI should
`kubectl wait --for=condition=Established crd/<name>` before creating CRs, or they get `no
matches for kind "Backup"`. The OpenAPI document that `kubectl explain` reads is published
a few seconds after that.

**Scope** is a design decision, not a detail. A namespaced kind belongs to a tenant: RBAC
in their namespace covers it, and it is deleted with the namespace. A cluster-scoped kind
describes something cluster-wide (a node pool, a namespace, a tenant) and only cluster
admins usually see it. A kind that *creates* namespaces must be cluster-scoped: it can't
live inside the thing it creates.

### Designing the API

Copy the built-in conventions; users already know them.

- **`spec` is desired state, written by users. `status` is observed state, written by the
  controller.** Never the other way round, and never mix them.
- **Declarative, not imperative.** `replicas: 3`, not `scaleUp: true`. `tier: gold`, not
  `upgrade: true`. The controller works out how to get there.
- **Names**: camelCase fields, units in the name or the type (`timeoutSeconds`), enums as
  strings with capitalised or lowercase values used consistently, quantities as strings
  (`"500m"`, `"4Gi"`) parsed with the Kubernetes quantity rules.
- **Avoid booleans that will grow a third state.** `deletionPolicy: Retain | Delete` ages
  better than `deleteData: true`.
- **Optional with a default** beats required whenever there is a sane default.
- **Status conditions.** A list of `{type, status, reason, message, observedGeneration,
  lastTransitionTime}` (Go: `metav1.Condition`). `type` is a positive adjective (`Ready`,
  `Available`), `status` is `True`/`False`/`Unknown`, `reason` is a CamelCase word a
  program can switch on (`InvalidSpec`, `QuotaExceeded`), `message` is for humans.
  `kubectl wait --for=condition=Ready` works on any kind that follows this.
- **`metadata.generation` and `status.observedGeneration`.** The API server increments
  `generation` on every change to spec (anything outside `metadata` and `status`) when the
  status subresource is on. The controller copies the generation it acted on into
  `status.observedGeneration` (and into each condition). A client can then tell "Ready,
  for the spec I just applied" from "Ready, for the old spec, and the controller hasn't
  caught up yet".

### Structural schemas and pruning

In `apiextensions.k8s.io/v1` every version needs a **structural** schema: every object
and field has a `type`, and the shape is fully described, not hidden inside `anyOf` or
`oneOf`. Three things depend on it:

- **Pruning.** Fields the schema doesn't declare are **dropped** before the object is
  stored, just like unknown fields on built-in kinds. That keeps typos (`replica:`) and
  garbage out of etcd. Opt a subtree out with `x-kubernetes-preserve-unknown-fields: true`
  (for genuinely free-form data, such as embedded Helm values), sparingly.
- **Defaulting** (below).
- **Field validation in kubectl.** kubectl (1.27+) asks the server for strict field
  validation, so an unknown field is an error at apply time: `strict decoding error:
  unknown field "spec.colour"`. With `--validate=false` (or a client that doesn't ask),
  the same field is silently pruned. Either way it is never stored.

Two schema extensions matter for lists, because server-side apply merges by them:
`x-kubernetes-list-type: set` (scalars, no duplicates allowed) and
`x-kubernetes-list-type: map` with `x-kubernetes-list-map-keys: [name]` (objects merged
by key, so two managers can own different entries). The default, `atomic`, makes the
whole list one field.

### OpenAPI validation

The schema is OpenAPI v3, which covers per-field checks:

| Keyword | Example |
|---|---|
| `type`, `format` | `type: integer, format: int32`; `type: string, format: date-time` |
| `required` | `required: [database]` on the parent object |
| `enum` | `enum: [bronze, silver, gold]` |
| `pattern` | `pattern: '^[a-z][a-z0-9-]*$'` (a regular expression) |
| `minLength`, `maxLength` | strings |
| `minimum`, `maximum` | numbers |
| `minItems`, `maxItems` | arrays |

Bounds are not just tidiness: the API server estimates the worst-case cost of every CEL
rule from them, and an unbounded string or list can make a rule's estimated cost too high
to install (`estimated rule cost exceeds budget`). Put `maxLength` and `maxItems` on
anything a rule touches.

### Defaults

`default:` in the schema fills a missing field. Defaults are applied when an object
arrives (create, update, apply) **and when it is read back from etcd**, which is how a
field added in a later release appears on old objects without a migration. A default
read from etcd isn't written back until something updates the object, so backups and
tools that read etcd directly won't see it.

Nested defaults need their parent to exist: give an optional object `default: {}` so its
children's defaults apply even when the user omits the whole object. A defaulted value
must itself pass validation.

### CEL validation rules

Some checks span fields, depend on the previous value, or need logic. CRDs express those
with **CEL** (Common Expression Language), the same language as ValidatingAdmissionPolicy
in [07/l02](../../07-kubernetes-production/l02-admission-and-policy/), placed in the
schema with `x-kubernetes-validations`:

```yaml
spec:
  type: object
  x-kubernetes-validations:
  - rule: "self.keepDays <= 30 || self.offsite"
    message: keeping more than 30 days needs offsite storage
  properties:
    database:
      type: string
      maxLength: 63
      x-kubernetes-validations:
      - rule: "self == oldSelf"
        message: database is immutable
```

- **`self`** is the value of the node the rule is attached to. Attach a cross-field rule
  to the nearest common parent; attach a rule about one field to that field, so the error
  names its path.
- **`oldSelf`** makes it a **transition rule**: it only runs on updates, and only when
  the field existed before. `self == oldSelf` is the standard immutability check.
  Transition rules can encode one-way doors too: `!(oldSelf == 'gold' && self ==
  'bronze')`.
- At the root, rules can read `self.metadata.name` (and `generateName`), which is how you
  enforce a naming scheme.
- `message` is a fixed string; `messageExpression` builds one with CEL (`'keepDays ' +
  string(self.keepDays) + ' is too long'`); `reason` and `fieldPath` refine the error.
- Libraries: string functions, regular expressions (`matches`), lists (`all`, `exists`),
  URLs, IP and CIDR, and **quantities**: `isQuantity(s)`, `quantity(s).compareTo(quantity('4'))`,
  `quantity(s).isLessThan(...)`. Guard a rule that parses: `!isQuantity(self.cpu) ||
  quantity(self.cpu)...`, so a malformed value gets the format error, not a confusing
  evaluation error.
- An optional field might be absent: `has(self.offsite)` tests for it. With a default it
  is always present by the time rules run, because defaulting comes first.

Where each kind of check belongs:

| Check | Put it in |
|---|---|
| Shape, types, ranges, formats, enums | the OpenAPI schema |
| Cross-field, immutability, one-way transitions, naming | CEL rules in the CRD |
| Cluster-wide policy across many kinds ("no `latest` tags anywhere") | ValidatingAdmissionPolicy |
| Anything that needs other objects ("the referenced Secret must exist") | a validating webhook, or the controller reporting a condition |

**Ratcheting.** Tightening a schema used to make every old object that violated the new
rule impossible to update, even for an unrelated change. Since Kubernetes 1.30 the server
ratchets: an update is allowed if the invalid field didn't change. You still have to fix
the old objects eventually.

### Subresources and printer columns

**`status`** (`subresources: {status: {}}`) splits the object into two endpoints:

- writes to the main endpoint ignore `status` (a user can't forge "Ready"), and changes to
  spec bump `metadata.generation`;
- writes to `/status` ignore everything except `status` (labels and annotations sent there
  are dropped too), and don't bump `generation`;
- RBAC sees `backups` and `backups/status` as separate resources, so users get spec and
  the controller gets status.

Spec and status still share one `resourceVersion`, so a controller's status write can get
a 409 because a user just edited spec. Turning on `status` for a version that is already in
use silently breaks controllers that wrote status through the main endpoint; introduce it
with a new version.

**`scale`** maps `specReplicasPath`, `statusReplicasPath` and `labelSelectorPath` onto the
`autoscaling/v1` `Scale` kind, so `kubectl scale` and a HorizontalPodAutoscaler work on
your kind. Making replicas exist is still the controller's job.

**`additionalPrinterColumns`** are rendered by the server (kubectl asks for a `Table`),
each a `name`, a `type` (`string`, `integer`, `date`...) and a `jsonPath`. JSONPath
filters work for conditions: `.status.conditions[?(@.type=="Ready")].status`.
`priority: 1` hides a column until `-o wide`. `NAME` is always first; add `Age` (type
`date`, `.metadata.creationTimestamp`) yourself if you set any columns, because the
default columns are replaced.

### Versions and conversion, briefly

Your API will change. A CRD lists several `versions`; each can be `served`, exactly one is
the `storage` version, and old ones can carry `deprecated: true` with a
`deprecationWarning` that kubectl prints.

- With `conversion.strategy: None` (the default), the server only rewrites `apiVersion`
  between versions. That's only correct if the schemas are identical.
- With `strategy: Webhook`, the API server sends a `ConversionReview` to your HTTPS
  service whenever it needs another version. The webhook must convert **losslessly** in
  both directions (a field missing from the storage version is lost on the next write),
  keep `metadata` except labels and annotations, and stay up: while it is down, reads and
  writes of that kind fail in every version except the stored one, and garbage collection
  and namespace deletion can stall. It is now part of your control plane.
- Changing the storage version doesn't rewrite stored objects. `status.storedVersions`
  lists every version that might still be in etcd; you can't stop serving one until every
  object has been rewritten (storage version migration) and the list trimmed.

The safe pattern: add fields with defaults (no new version needed), and only add a version
for a real shape change, with a round-trip test for the conversion.

### Where the schema comes from

Writing schemas by hand is fine for a lesson and painful for a real API. In Go projects,
**controller-gen** (Kubebuilder) generates the CRD from Go types and comment markers:
`// +kubebuilder:validation:MaxLength=30`, `// +kubebuilder:default=bronze`,
`// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="team is
immutable"`, `// +kubebuilder:subresource:status`, `// +kubebuilder:printcolumn:...`. A
field whose JSON tag has no `omitempty` becomes required. Regenerate (`make manifests`)
after every change to the types, or the CRD and the code drift apart. *Programming
Kubernetes* ch. 5 covers the older `k8s.io/code-generator` route (deepcopy, clientsets,
informers and listers for your own types), which is still how typed clients for CRDs are
generated.

## Try it

A small namespaced CRD, different from the challenge's:

```bash
cat >/tmp/backup-crd.yaml <<'EOF'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: backups.try.course.example.dev
  labels: {course: platform-engineering}
spec:
  group: try.course.example.dev
  scope: Namespaced
  names: {kind: Backup, plural: backups, singular: backup, shortNames: [bk]}
  versions:
  - name: v1alpha1
    served: true
    storage: true
    subresources: {status: {}}
    additionalPrinterColumns:
    - {name: Database, type: string, jsonPath: .spec.database}
    - {name: Keep, type: integer, jsonPath: .spec.keepDays}
    - {name: Age, type: date, jsonPath: .metadata.creationTimestamp}
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            required: [database]
            x-kubernetes-validations:
            - rule: "self.keepDays <= 30 || self.offsite"
              message: keeping more than 30 days needs offsite storage
            properties:
              database:
                type: string
                maxLength: 63
                x-kubernetes-validations:
                - {rule: "self == oldSelf", message: database is immutable}
              keepDays: {type: integer, minimum: 1, maximum: 365, default: 7}
              offsite: {type: boolean, default: false}
          status:
            type: object
            properties:
              lastSuccess: {type: string, format: date-time}
EOF
kubectl apply -f /tmp/backup-crd.yaml
kubectl wait --for=condition=Established crd/backups.try.course.example.dev
kubectl get crd backups.try.course.example.dev -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
kubectl create namespace m13-try
```

Defaults, seen through a server-side dry run (nothing is stored):

```bash
bk() { printf 'apiVersion: try.course.example.dev/v1alpha1\nkind: Backup\nmetadata: {name: orders}\nspec: %s\n' "$1"; }
bk '{database: orders}' | kubectl -n m13-try create --dry-run=server -o yaml -f - | sed -n '/^spec:/,$p'
# spec:
#   database: orders
#   keepDays: 7
#   offsite: false
```

Validation, three ways:

```bash
bk '{database: orders, keepDays: 90}' | kubectl -n m13-try create --dry-run=server -f -
# The Backup "orders" is invalid: spec: Invalid value: keeping more than 30 days needs offsite storage
bk '{database: orders, keepDays: 900, offsite: true}' | kubectl -n m13-try create --dry-run=server -f -
# The Backup "orders" is invalid: spec.keepDays: Invalid value: 900: spec.keepDays in body should be less than or equal to 365
bk '{database: orders, colour: blue}' | kubectl -n m13-try create --dry-run=server -f -
# ... strict decoding error: unknown field "spec.colour"
bk '{database: orders, colour: blue}' | kubectl -n m13-try create --dry-run=server --validate=false -o jsonpath='{.spec}{"\n"}' -f -
# {"database":"orders","keepDays":7,"offsite":false}      <- pruned
```

A real object, an immutable field, and the status split:

```bash
bk '{database: orders}' | kubectl -n m13-try create -f -
kubectl -n m13-try patch backup orders --type merge -p '{"spec":{"database":"payments"}}'
# The Backup "orders" is invalid: spec.database: Invalid value: "payments": database is immutable
kubectl -n m13-try patch backup orders --type merge -p '{"status":{"lastSuccess":"2026-01-01T00:00:00Z"}}'
# backup.try.course.example.dev/orders patched (no change)       <- status ignored here
kubectl -n m13-try patch backup orders --subresource=status --type merge -p '{"status":{"lastSuccess":"2026-01-01T00:00:00Z"}}'
kubectl -n m13-try get bk
# NAME     DATABASE   KEEP   AGE
# orders   orders     7      5s
kubectl -n m13-try get backup orders -o jsonpath='gen={.metadata.generation} status={.status}{"\n"}'
# gen=1 status={"lastSuccess":"2026-01-01T00:00:00Z"}             <- status writes don't bump generation
kubectl explain backup.spec        # works a few seconds after the CRD is established
```

Clean up (deleting the CRD would delete the Backup too):

```bash
kubectl delete namespace m13-try
kubectl delete crd backups.try.course.example.dev
rm /tmp/backup-crd.yaml
```

## Common mistakes

- **`metadata.name` not `<plural>.<group>`**: the CRD is refused.
- **`subresources: {status: }`** (YAML null) instead of `status: {}`: refused.
- **Creating CRs right after the CRD** in one `kubectl apply` or one Helm release: `no
  matches for kind` until it's Established. Wait, or apply CRDs in an earlier step or
  sync wave.
- **Fields vanish after apply.** The schema doesn't declare them, so they were pruned.
  kubectl's strict validation usually tells you; other clients don't.
- **A default that never applies**, because its parent object is optional and has no
  `default: {}`.
- **CEL on unbounded fields**: `estimated rule cost exceeds budget`. Add `maxLength` /
  `maxItems`.
- **Immutability with `self == oldSelf` on an optional field** doesn't stop someone
  removing it (the rule doesn't run when the new value is absent). Put the rule on the
  parent: `has(oldSelf.x) == has(self.x)` and compare there.
- **Writing status through the main endpoint** once the status subresource is on: silently
  ignored (`patched (no change)`).
- **Free-form everything** (`x-kubernetes-preserve-unknown-fields` at the top): no
  validation, no pruning, no `kubectl explain`, and a controller that has to defend
  itself against any input.
- **Deleting a CRD** to "reinstall" it: every CR of that kind is gone.

## AWS ↔ GCP

CRDs behave the same on EKS and GKE, and both providers use them heavily: GKE ships
`BackendConfig`, `ManagedCertificate` and the Gateway API kinds; EKS add-ons ship
`TargetGroupBinding` (AWS Load Balancer Controller) and others. Both clouds also expose
their *cloud* resources as CRDs so a platform can be driven from Kubernetes: Config
Connector on GCP (a `StorageBucket` CR becomes a bucket) and ACK, AWS Controllers for
Kubernetes (an `s3.services.k8s.aws` `Bucket`). Crossplane does the same across clouds.
On managed control planes you can't see the API server's logs by default; a CEL rule that
fails to compile shows up only in the CRD's status and the apply error, so read both.

## Check yourself

1. A CRD's `metadata.name` is `tenants.platform.example.com`. What are its group and plural,
   and at what URL is a cluster-scoped object `acme` served (version `v1`)?
2. A user sends `spec.replica: 3` (a typo) with a client that doesn't use strict
   validation. What is stored, and what does a pruning-free (`preserve-unknown-fields`)
   schema store instead?
3. Where do you put "`tier` can't go from gold to bronze", and why does it not stop anyone
   *creating* a bronze tenant?
4. With the status subresource on, a user runs `kubectl edit` and changes
   `status.conditions`. What happens? What happens to `metadata.generation` when the
   controller writes status?
5. You add a new optional field `spec.backupWindow` with a default. Do existing objects
   need migrating? What does a client reading an old object see?
6. When is a validating webhook still the right tool, given CEL rules in the CRD?

<details>
<summary>Answers</summary>

1. Group `platform.example.com`, plural `tenants`;
   `/apis/platform.example.com/v1/tenants/acme`.
2. With a structural schema, `replica` is pruned and nothing about it is stored (`replicas`
   stays at its default or previous value: the typo silently does nothing, which is why
   strict validation in clients matters). With preserve-unknown-fields it is stored as is,
   and the controller has to cope.
3. A transition rule (`oldSelf`) on `spec.tier`, for example `!(oldSelf == 'gold' && self
   == 'bronze')`. Transition rules only run on updates where an old value exists; a create
   has no `oldSelf`.
4. The change to status is ignored (the main endpoint drops status), so the edit appears
   to succeed with no change. Status writes go through `/status` and don't bump
   `generation`; only spec changes do.
5. No migration: defaults are applied when objects are read from etcd, so clients see the
   default on old objects at once. It's only written to etcd when the object is next
   updated.
6. When the check needs other objects or outside data (a referenced Secret must exist, a
   name must be unique across namespaces, a quota service must approve), or must mutate.
   CEL in a CRD only sees the object (and its old version).

</details>

## The challenge

[challenge/README.md](challenge/README.md): write the CRD for the platform's
`TenantNamespace` API: structural schema, defaults, formats, a cross-field quantity rule,
immutability and transition rules, a naming rule, the status subresource and printer
columns. The grader sends good and bad objects and checks what the API server says.

## Further reading

- *Programming Kubernetes* (Hausenblas & Schimanski), ch. 4 "Using Custom Resources" (CRDs,
  discovery, validation, subresources, printer columns) and ch. 9 "Advanced Custom
  Resources" (versions, conversion webhooks, structural schemas, pruning, defaulting);
  ch. 8 "Custom API Servers" for the aggregated alternative; ch. 5 "Automating Code
  Generation" for typed clients. The book's CRDs are `apiextensions.k8s.io/v1beta1`
  (removed in 1.22) and predate CEL rules and ratcheting; use it for the ideas.
- *Kubernetes Cookbook* (Naik, Goasguen & Michaux), 2nd ed., ch. 15 "Extending Kubernetes"
  (a first CRD, and why a CRD alone does nothing).
- *Go for DevOps* (Doak & Justice), ch. 14 (CRDs, schemas, Kubebuilder markers).
- Extend the Kubernetes API with CustomResourceDefinitions (schemas, defaulting, pruning,
  CEL rules, subresources, printer columns):
  <https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definitions/>
- Versions in CustomResourceDefinitions (conversion, storage versions):
  <https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/>
- CEL in Kubernetes (libraries, cost, quantity functions):
  <https://kubernetes.io/docs/reference/using-api/cel/>
- API conventions (spec and status, conditions, generation):
  <https://github.com/kubernetes/community/blob/master/contributors/devel/sig-architecture/api-conventions.md>
- Kubebuilder book, CRD validation and generation markers:
  <https://book.kubebuilder.io/reference/markers/crd-validation>
