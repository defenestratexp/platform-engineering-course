# l06 Choosing and operating: Helm vs Kustomize, GitOps rendering, and upgrade traps

By the end you can choose Helm, Kustomize or both for a given job and defend it, explain how
Argo CD, Flux and Config Sync render each and what that changes, keep secrets out of charts,
recognise the upgrade traps that turn a reviewed chart change into an outage (immutable
fields, CRDs, renamed and adopted resources), and review a packaging change with a checklist.

## Why it matters on a platform team

Packaging decisions outlive the people who made them. The choice between a shared chart and a
Kustomize base, or how a GitOps tool renders either, decides how every service team ships for
years, and most packaging incidents aren't template bugs: they're a reviewed, valid change that
the cluster can't apply in place, or applies and silently drops. The engineer who can spot
those in review, and knows the safe sequence to ship them, is the one people ask.

## Concepts

### What each tool is actually for

| | Helm | Kustomize |
|---|---|---|
| Model | templates + values → manifests | plain manifests + patches → manifests |
| Interface for users | a values file (a contract you design) | the whole YAML, patchable anywhere |
| Packaging and distribution | versioned charts in registries, dependencies | Git directories (and OCI artifacts via some GitOps tools) |
| Lifecycle | releases, revisions, rollback, hooks, `helm test` | none: `kubectl apply`, or the GitOps tool |
| Logic | conditionals, loops, functions | none by design (components and generators at most) |
| Best at | software you distribute to many consumers; third-party software | your own manifests with a handful of per-environment differences |

Typical, defensible combinations on a platform team:

- **Third-party components** (ingress controllers, cert-manager, external-secrets, monitoring):
  the vendor's Helm chart, values per environment in Git, and a Kustomize patch (or
  post-renderer) for the one field the chart lacks.
- **The platform's own "service" chart**: one Helm chart (often built on a library chart)
  that product teams consume with a small values file. The values file and schema are the
  golden path's interface.
- **Platform config that isn't an app** (namespaces, RBAC, quotas, policies, per-cluster
  settings): plain YAML with Kustomize overlays per cluster or environment.
- **Avoid**: charts where every field is a value (a worse YAML), Kustomize trees so deep that
  nobody can say what renders without building it, and Helm-of-Kustomize-of-Helm chains.

### How GitOps tools render them

The tool that applies your manifests decides which features of Helm you actually get:

| | Argo CD | Flux | Config Sync (GKE) |
|---|---|---|---|
| Helm | renders with `helm template`, then applies and tracks the objects itself. **No Helm release exists**: `helm list` shows nothing | the helm-controller runs real `helm install/upgrade`: release Secrets, history, `helm list` all work | renders charts (from Artifact Registry or other OCI/HTTP repos) and applies the output; no Helm release |
| Kustomize | built in (`kustomize build`), with optional `helmCharts` support | built in (kustomize-controller) | built in, through its hydration (rendering) step |
| Helm hooks | mapped to sync phases: pre-install/pre-upgrade → PreSync (on **every** sync), post-* → PostSync; `test` hooks aren't run | real Helm hooks, plus tests if enabled | rendered as plain objects; no hook semantics |
| `lookup` | returns nothing | works | returns nothing |
| Drift | detected continuously, optionally self-healed | detected and corrected on each reconcile (drift detection is opt-in for Helm releases) | continuously reconciled; changes outside Git are reverted |

The practical consequences: a chart that relies on `lookup` or on hooks running exactly once
behaves differently under Argo CD and Config Sync than under `helm install`. "Roll back" means
reverting Git, not `helm rollback`. And because GitOps tools own the objects, mixing in manual
`helm upgrade` or `kubectl apply` gives you two sources of truth that fight. Pick one owner per
object.

### Drift

Helm doesn't detect drift. It compares its own manifests and patches what changed between them
(three-way for built-in kinds, see [l01](../l01-helm-releases/)); a field someone edited by hand
that the chart never touches stays edited until something reconciles it. `helm diff upgrade`
(plugin) shows the difference against the live state before an upgrade. GitOps tools close the
gap by comparing live state to Git continuously. If you deploy with plain Helm from a pipeline,
add a drift check (diff in a scheduled job) or accept that the cluster is only right just after
a deploy.

### Secrets in charts: don't

A value passed to Helm is stored in the release record (readable by anyone who can read Secrets
in the namespace), usually lives in a values file in Git, and appears in `helm get values`
output in CI logs. Options, best first:

1. **The chart references a Secret it doesn't create.** A secrets operator creates it from a
   real store: External Secrets Operator syncing from Google Secret Manager or AWS Secrets
   Manager, or the Secret Manager / Secrets Store CSI driver mounting secrets directly. The
   chart takes `existingSecret: orders-db` as a value.
2. **Workload identity instead of a secret**: the pod gets cloud credentials from its
   Kubernetes service account (Workload Identity on GKE, IRSA or Pod Identity on EKS), and
   uses IAM auth to the database where possible.
3. **Encrypted in Git** (SOPS with Cloud KMS, Sealed Secrets) when there's no secret store. Still
   no plaintext in values passed to Helm.

A chart that "manages its own Secret" for convenience also runs into ownership: if the Secret
already exists (created by the secrets operator), Helm refuses to touch it, and you mustn't
make it adopt it (next section).

### Upgrade traps

Every one of these passes `helm lint`, renders cleanly, and often passes review.

**Immutable fields.** Some fields can't change after creation; the upgrade fails with
`field is immutable`, partway through applying the release:

| Object | Immutable fields that bite |
|---|---|
| Deployment, StatefulSet, DaemonSet, ReplicaSet | `spec.selector` |
| StatefulSet | also `volumeClaimTemplates`, `serviceName`, `podManagementPolicy` |
| Job | `spec.template`, `spec.selector` |
| Service | `clusterIP`, `ipFamilies` (changing `type` back and forth also trips on `clusterIP`) |
| PersistentVolumeClaim | `storageClassName`, `accessModes`; size can only grow |

The selector case is the common one: someone adds a version or chart label to the selector
helper. Fix by putting selectors back; if a change is truly needed, it's a migration (new object
with a new name alongside the old, move traffic, delete the old), not an upgrade. `--force`
(delete and recreate) "works" by taking every pod down at once.

**CRDs.** Helm installs files in a chart's `crds/` directory on first install only. It never
upgrades them and never deletes them. A chart version that adds a field to a CRD and starts
setting it in a custom resource upgrades cleanly, and the API server **prunes** the unknown
field from the stored object, without an error. Ship CRD changes separately: apply them with
`kubectl apply --server-side` (or a dedicated CRD chart, or the GitOps tool) **before** the
chart upgrade. And remember that a CRD is cluster-wide: changing it changes the API for every
namespace, and deleting it deletes every resource of that kind.

Once Helm's stored manifest contains the new field, fixing the CRD isn't always enough: an
upgrade compares the old and new manifests, and for custom resources Helm 3 sends only the
difference between them, so an unchanged manifest sends nothing and the pruned field stays
missing. Re-apply that resource (or recreate it) after the CRD is fixed.

**Renamed or removed resources.** Helm deletes objects that the previous revision had and the
new one doesn't. Rename a Service and every client using the old DNS name breaks the moment the
upgrade finishes; rename a PVC and the data is gone with it. Rename in two releases: add the new
object alongside the old, migrate users, then remove the old one. `helm.sh/resource-policy: keep`
on an object makes Helm leave it behind on uninstall and on removal from the chart (it becomes
unmanaged).

**Ownership and adoption.** Helm marks what it owns with
`app.kubernetes.io/managed-by: Helm` and the annotations `meta.helm.sh/release-name` and
`meta.helm.sh/release-namespace`. If a chart renders an object that already exists without
them, the upgrade fails: `exists and cannot be imported into the current release: invalid
ownership metadata`. You can make Helm adopt it by adding those labels and annotations, which
is right when you're migrating something to Helm on purpose, and wrong when another controller
(a secrets operator, another release, a GitOps tool) owns it: now two owners write the same
object, and uninstalling the release deletes it.

**Removed API versions.** A chart that still renders `policy/v1beta1` installs on old
clusters and fails on new ones. Worse, a release **installed** with a since-removed API can't be
upgraded or rolled back after the cluster upgrade, because Helm can't read the stored manifest
back. Validate charts against the target version before cluster upgrades
([l04](../l04-testing-charts/)); the `helm-mapkubeapis` plugin rewrites stored release
manifests when you're already stuck.

**Values that move.** A renamed values key in a new chart version silently drops the user's
setting (unknown keys are ignored), unless the schema forbids unknown keys. Keep old keys working
for a release, or fail loudly with `fail` and a message naming the new key.

**Helm 4 and server-side apply.** Releases first installed by Helm 4 use server-side apply,
which tracks field ownership on the server. Mixing tools that apply the same objects with
different field managers then produces conflicts instead of silent overwrites. Releases carried
over from Helm 3 keep client-side apply.

### Shipping a risky chart change safely

1. Diff first: `helm diff upgrade` (or `helm template` old and new and diff), and read
   deletions and selector changes first.
2. Server-side dry run against the real cluster: `helm upgrade --dry-run=server`.
3. Ship CRD changes before the chart, as their own change.
4. Renames and selector changes as migrations across releases, never in one upgrade.
5. Upgrade with `--wait` and a realistic `--timeout`, watch it, and know your rollback (and what
   a rollback won't undo: CRDs, data, deleted objects).

### Review checklist for a chart or overlay change

- [ ] Chart `version` bumped; `appVersion` bumped if the app changed; changelog line.
- [ ] Selector labels unchanged; no version-like values in them.
- [ ] No object renamed or removed without a migration plan (Services, PVCs, Secrets above all).
- [ ] No immutable field changed (table above).
- [ ] CRD changes shipped separately and first; no templates depend on CRD fields not yet installed.
- [ ] No secret values in values files or defaults; secrets referenced, not created.
- [ ] Schema updated for new values; renamed values still work or fail loudly.
- [ ] Renders and validates against the **next** Kubernetes version too.
- [ ] Unit tests or goldens updated, and the diff read; `helm test` still meaningful.
- [ ] Hooks idempotent, with delete policies and sensible weights.
- [ ] For Kustomize: every overlay builds; images and patches verified in rendered output.
- [ ] Ownership clear: one tool (and one release) owns each object.

## Try it

An immutable selector and a renamed Service, safely in a scratch namespace.

```bash
cd "$(mktemp -d)"
helm create app >/dev/null
kubectl --context k3d-practice create namespace l06-try
helm --kube-context k3d-practice -n l06-try install app ./app --wait
```

**1. Change the selector.**

```bash
sed -i 's|^app.kubernetes.io/instance: {{ .Release.Name }}$|&\napp.kubernetes.io/version: {{ .Chart.AppVersion }}|' app/templates/_helpers.tpl
grep -A3 'define "app.selectorLabels"' app/templates/_helpers.tpl
helm --kube-context k3d-practice -n l06-try upgrade app ./app --wait --timeout 60s
helm --kube-context k3d-practice -n l06-try history app
```

`spec.selector: Invalid value ... field is immutable`, and a failed revision.

**2. Undo the selector change, rename the Service, and watch the old one disappear.**

```bash
sed -i '/^app.kubernetes.io\/version: {{ .Chart.AppVersion }}$/d' app/templates/_helpers.tpl
helm --kube-context k3d-practice -n l06-try upgrade app ./app --wait
sed -i 's/name: {{ include "app.fullname" . }}$/name: {{ include "app.fullname" . }}-api/' app/templates/service.yaml
helm --kube-context k3d-practice -n l06-try template app ./app | grep -B2 -A2 'kind: Service'
helm --kube-context k3d-practice -n l06-try upgrade app ./app --wait
kubectl --context k3d-practice -n l06-try get svc
```

Only `app-api` remains. Anything that called `http://app.l06-try` is now broken, and the
upgrade reported success.

**3. Ownership.**

```bash
kubectl --context k3d-practice -n l06-try create secret generic app-db --from-literal=password=x
cat > app/templates/secret.yaml <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: {{ .Release.Name }}-db
stringData:
  password: from-the-chart
EOF
helm --kube-context k3d-practice -n l06-try upgrade app ./app 2>&1 | tail -1
```

`invalid ownership metadata`: Helm won't take over an object it didn't create.

**Clean up:**

```bash
helm --kube-context k3d-practice -n l06-try uninstall app
kubectl --context k3d-practice delete namespace l06-try
```

## Common mistakes

- **Version labels in selectors.** `field is immutable` on the next upgrade.
- **CRD changes in `crds/` expected to upgrade.** They don't; the new field is pruned silently.
- **Renaming a Service or PVC in a chart.** Helm deletes the old one. Callers break; data goes.
- **Adopting someone else's object** by adding Helm's ownership metadata. Two writers, and an
  uninstall that deletes it.
- **`--force` to get past an immutable field.** Every pod down at once.
- **Secrets in values.** In Git, in CI logs, and in every release record.
- **Manual `helm upgrade` against a GitOps-managed release.** The controller reverts it, or
  worse, two tools fight.
- **Relying on hooks or `lookup` under Argo CD or Config Sync.** PreSync on every sync; `lookup`
  empty.
- **Upgrading the cluster before checking charts for removed APIs.** Releases that can't be
  upgraded or rolled back.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| GitOps that renders Helm and Kustomize | Config Sync (`RootSync`/`RepoSync`; Helm from Artifact Registry with Workload Identity), or Argo CD | Argo CD or Flux |
| Secret store for charts to reference | Secret Manager via External Secrets Operator, or the Secret Manager add-on (CSI) | Secrets Manager / Parameter Store via External Secrets Operator, or the Secrets Store CSI provider |
| Identity instead of secrets | Workload Identity Federation for GKE | IRSA or EKS Pod Identity |
| Encrypting secrets in Git | SOPS with Cloud KMS | SOPS with AWS KMS |
| Finding removed APIs before an upgrade | GKE deprecation insights and upgrade pauses | EKS upgrade insights |

## Check yourself

1. A team wants a Kustomize base for a third-party ingress controller "so we can patch
   anything". What would you suggest instead, and why?
2. Your chart relies on a `pre-upgrade` migration hook and on `lookup`. What changes when Argo
   CD deploys it?
3. A chart's `crds/` adds a field and the chart starts setting it. After the upgrade the field
   isn't in the live object. Why, and what is the fix order?
4. A PR renames Service `orders` to `orders-api`. What happens on upgrade, and how would you
   ship the rename?
5. `helm upgrade` fails with `invalid ownership metadata` for a Secret. When is adding Helm's
   annotations the right fix, and when the wrong one?
6. Why does a release installed with a removed API version become stuck after a cluster upgrade?

<details>
<summary>Answers</summary>

1. Use the vendor's chart with values in Git, and patch only the missing fields with Kustomize
   (`helmCharts`) or a post-renderer. You keep upstream upgrades and the documented knobs
   instead of maintaining a fork of rendered YAML.
2. Argo CD renders with `helm template`: the hook becomes a PreSync resource that runs on
   every sync (so it must be idempotent), `lookup` returns nothing, and there is no Helm
   release to `helm rollback`.
3. Helm never upgrades `crds/`, so the API server's schema lacks the field and prunes it. Apply
   the CRD first (server-side), then upgrade the chart; if the release already contains the
   field, re-apply or recreate the resource, because an unchanged manifest sends no patch.
4. Helm creates `orders-api` and deletes `orders`; everything calling `orders` breaks.
   Ship it as a migration: add `orders-api` alongside `orders`, move callers, then remove
   `orders` in a later release.
5. Right when you're deliberately bringing an unmanaged object under this release. Wrong when
   another owner (a secrets operator, a GitOps tool, another release) manages it: two
   writers, and uninstalling the release deletes it.
6. Helm decodes the previous revision's manifest to compute the upgrade (and to roll back).
   Objects in an API version the server no longer serves can't be mapped, so both fail until
   the stored manifest is rewritten (helm-mapkubeapis) or the release is rebuilt.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a reviewed chart upgrade that has failed every
deploy: a Secret the chart may not own, a selector that can't change, a CRD field that never
arrives, and a rename that would break every caller. Ship it in place, with no downtime.

## Further reading

- _Learning Helm_ (Butcher, Farina & Dolitsky), ch. 6 "Advanced Chart Features" (CRDs in
  charts, `resource-policy`), ch. 3 (upgrades and rollback).
- _Production Kubernetes_ (Rosso, Lander, Brand & Harris), ch. 16 "Platform Abstractions"
  (templating vs custom resources; Helm plus Kustomize as a middle ground).
- _Cloud Native DevOps with Kubernetes_, 2nd ed. (Domingus & Arundel), ch. 12 (choosing
  between deployment tools; secrets with SOPS) and ch. 14 (continuous deployment, GitOps).
- _Argo CD: Up and Running_ (Block & Hernandez), ch. 5 "Synchronizing Applications".
- Helm docs: [CRDs best practices](https://helm.sh/docs/chart_best_practices/custom_resource_definitions/),
  [Deprecated Kubernetes APIs](https://helm.sh/docs/topics/kubernetes_apis/).
- Argo CD: [Helm](https://argo-cd.readthedocs.io/en/stable/user-guide/helm/) (hook mapping).
  Flux: [Helm releases](https://fluxcd.io/flux/components/helm/helmreleases/).
  Config Sync: [Kustomize and Helm](https://cloud.google.com/kubernetes-engine/enterprise/config-sync/docs/concepts/kustomize),
  [overview](https://cloud.google.com/kubernetes-engine/enterprise/config-sync/docs/overview).
