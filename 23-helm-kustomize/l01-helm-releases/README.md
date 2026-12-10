# l01 Helm releases: revisions, state, upgrades and failed releases

By the end you can say exactly what `helm upgrade` does and in what order, find and read a
release's stored state, predict which values an upgrade will use, choose between `--wait`,
`--atomic` and plain upgrades on purpose, and get a stuck or failed release back to a known
good state without losing its history.

## Why it matters on a platform team

Most of what runs on a GKE or EKS cluster arrives as a Helm release: your own services, and
nearly every third-party component (ingress controllers, cert-manager, external-secrets,
monitoring stacks). When a deploy fails at 2 a.m., the questions are always the same: what
is actually running, what did the last attempt change, why did it fail, and how do I get back.
Answering them fast means knowing where Helm keeps its state and what each command does to it,
not guessing from `kubectl get pods`.

## Concepts

[05 l08](../../05-kubernetes-core/l08-config-packaging/) introduced charts, releases and the
basic lifecycle. This lesson is the mechanism underneath.

### The vocabulary, precisely

| Term | What it is |
|---|---|
| **chart** | A package: `Chart.yaml` (metadata), `values.yaml` (defaults), `templates/` (Go templates that produce manifests), optional `charts/` (dependencies) and `crds/`. A directory or a `.tgz`. |
| **values** | The input to the templates: the chart's defaults merged with what the installer supplies. |
| **release** | One named installation of a chart in one namespace. Names are unique per namespace. |
| **revision** | One numbered version of a release. Every install, upgrade, rollback, and failed attempt gets a new number. |
| **manifest** | The rendered YAML for one revision: what Helm sent to the API server. |

Two clusters, or two namespaces, can run the same chart as differently named releases with
different values. The release name, not the chart, is the identity.

### What `helm upgrade` does, in order

```
1. load the chart (directory, .tgz, repo or oci:// reference) and its dependencies
2. compute values: chart defaults <- -f files in order <- --set flags in order
3. validate the values against values.schema.json, if the chart has one
4. render every template with the values, .Release, .Chart and .Capabilities
5. parse the output into Kubernetes objects (YAML errors stop here)
6. write the new revision record with status pending-upgrade
7. run pre-upgrade hooks and wait for them
8. update the objects: create the new ones, patch the changed ones, delete the ones
   that are no longer in the manifest
9. with --wait: wait for workloads to become ready, up to --timeout
10. run post-upgrade hooks
11. mark the new revision deployed and the previous one superseded
    (or the new one failed, if anything above went wrong)
```

Steps 1-5 happen on your machine. Nothing in the cluster changes until step 6. That is
why `helm template` and a client-side dry run can catch template bugs with no cluster at all.

Step 8 is a **three-way merge** for built-in kinds: Helm compares the previous revision's
manifest, the new manifest and the live object, and patches only what its own manifests
changed. A field someone set with `kubectl edit` that the chart never mentions survives the
upgrade; a field the chart sets is put back to the chart's value. For custom resources Helm 3
uses a plain merge patch between the old and new manifests only, so a change made to the
live object behind Helm's back can survive upgrades indefinitely. (Helm 4 installs new
releases with **server-side apply** instead, which tracks field ownership on the server.
Releases created by Helm 3 keep client-side patching after you move to Helm 4.)

Step 8 also **deletes** anything the previous revision had and the new one doesn't. Rename a
Service in a chart and Helm deletes the old one. That's correct bookkeeping and a classic
outage; [l06](../l06-choosing-and-operating/) covers it.

### Where the release state lives

Helm has no server. Each revision is stored in the release's namespace as a Secret of type
`helm.sh/release.v1`, named `sh.helm.release.v1.[release].v[revision]`, with labels that
make it queryable:

```bash
kubectl -n shop get secrets -l owner=helm --show-labels
# NAME                         TYPE                 ... LABELS
# sh.helm.release.v1.web.v3    helm.sh/release.v1   ... name=web,owner=helm,status=deployed,version=3
```

The payload is the whole revision: the chart (templates and default values), the values the
user supplied, the rendered manifest, hooks, notes, status and timestamps. It is gzipped JSON,
base64-encoded twice (once by Helm, once by the Secret):

```bash
kubectl -n shop get secret sh.helm.release.v1.web.v3 -o jsonpath='{.data.release}' \
  | base64 -d | base64 -d | gunzip | jq '{status: .info.status, values: .config}'
```

Consequences worth remembering:

- **Anyone who can read Secrets in the namespace can read every value ever passed to every
  revision.** A password passed with `--set` is in there in clear text. Don't pass secrets as
  values ([l06](../l06-choosing-and-operating/)).
- `helm list`, `history`, `rollback` and `get` all read these Secrets. Delete them and Helm
  forgets the release, although its objects keep running.
- Helm keeps the last 10 revisions per release by default (`--history-max` on upgrade; `0`
  means unlimited). A run of failed upgrades can push your last good revision out of history.
- `HELM_DRIVER=configmap` stores records as ConfigMaps (no confidentiality at all), and
  `sql` in a database. Secrets is the default and what you'll meet.

### Release statuses, and the lock

| Status | Meaning |
|---|---|
| `deployed` | the current, successful revision. Exactly one per release, normally |
| `superseded` | an older revision that was deployed once |
| `failed` | an attempt that didn't complete: a manifest was rejected, a hook failed, or `--wait` timed out |
| `pending-install`, `pending-upgrade`, `pending-rollback` | an operation is in progress, **or was interrupted** |
| `uninstalled` | only seen with `uninstall --keep-history` |

Helm refuses to start an upgrade while the latest revision is `pending-*`:

```
Error: UPGRADE FAILED: another operation (install/upgrade/rollback) is in progress
```

That is a lock, and it protects you from two pipelines applying at once. But a `pending-*`
status is just a label on a Secret. If the process that wrote it died (a CI runner recycled, a
laptop closed, a `kill -9`), nothing will ever clear it. Before you clear it yourself, make
sure no other `helm` process is really running against that release. Then either:

- `helm rollback [release] [last good revision]`: writes a new, deployed revision with the old
  manifest. History is kept, including the pending record.
- or delete the pending revision's Secret. The next upgrade reuses that revision number.

Never uninstall to "unstick" a release: you lose the history, and an uninstall deletes the
release's objects (usually including the Service your clients call).

### Which values an upgrade uses

Values are computed fresh for every upgrade from the chart's defaults plus what you pass
**on that command**. Previous revisions' values are not merged in, with one exception that
surprises people:

| Command | Values used |
|---|---|
| `helm upgrade web ./chart -f prod.yaml` | chart defaults + `prod.yaml`. Anything set earlier with `--set` is gone |
| `helm upgrade web ./chart` (no `-f`, no `--set`) | **the last release's values**, reused. Helm assumes you meant "same values, new chart" |
| `--reuse-values -f prod.yaml` | last release's values, then `prod.yaml` on top. New defaults from the chart are **not** picked up |
| `--reset-then-reuse-values` (3.14+) | the new chart's defaults, then last release's user values, then yours |
| `--reset-values` | chart defaults + what you pass, even with no flags |

`helm get values [release]` shows what the user supplied for the current revision
(`--revision N` for another, `--all` for the full computed set). That is the first command to
run when someone says "the setting came back" or "the setting disappeared". The cure is
boring: every value lives in a values file in Git, and the pipeline passes the same files
every time.

### Rendering without installing

| Command | Talks to the cluster? | Good for |
|---|---|---|
| `helm template [name] [chart]` | no | CI, diffs, feeding other tools. Renders as a fresh install; `lookup` returns nothing; `.Capabilities` are Helm's built-in defaults (override with `--kube-version`, `--api-versions`) |
| `helm install/upgrade --dry-run` (`=client`) | reads only | seeing install output, notes and hooks. Same limits as template |
| `helm install/upgrade --dry-run=server` | yes, read-only | real `.Capabilities` and `lookup` results, and the objects validated by the API server |
| `helm get manifest [release]` | yes | what Helm actually applied for a revision |
| `helm diff upgrade ...` (plugin) | yes | the change a real upgrade would make |

`helm template` output is pure YAML and deterministic, so it's what pipelines and GitOps tools
use. Dry-run output mixes in release metadata and notes, so don't feed it to `kubectl apply`.

### Defining success: `--wait`, `--timeout`, `--atomic`

By default `helm upgrade` succeeds as soon as the API server accepts the objects, the same as
`kubectl apply`. A Deployment whose new pods crash-loop is a "successful" upgrade.

- `--wait` makes Helm wait until Deployments, StatefulSets and DaemonSets have their new pods
  Ready, LoadBalancer Services have an address, and PVCs are bound, up to `--timeout` (default
  5m). `--wait-for-jobs` also waits for Jobs to complete. On timeout the revision is `failed`
  and the half-rolled-out objects stay as they are.
- `--atomic` (renamed `--rollback-on-failure` in Helm 4; the old name still works with a
  warning) adds an automatic rollback to the previous revision when the upgrade fails. It
  implies `--wait`.
- `--cleanup-on-fail` deletes objects that a failed upgrade newly created.
- `--force` (`--force-replace` in Helm 4) deletes and recreates changed objects instead of
  patching them: guaranteed downtime. Don't make it a pipeline default.

`--atomic` is tempting for pipelines and has costs. The failed pods are gone before anyone
looks at them, the pipeline goes red but production quietly runs the old version, and a
rollback can fail too. Many teams prefer `--wait` with a generous timeout, an alert on
`failed` releases, and a deliberate human or scripted rollback. Whichever you pick, give it a
timeout longer than your slowest image pull and rollout.

### Rollback is a new revision

`helm rollback web 3` doesn't restore a snapshot of the cluster. It takes revision 3's stored
manifest and applies it as a **new** revision (description `Rollback to 3`), using the same
merge as an upgrade. The failed revision stays in history for investigation. "Revision 6 is
deployed" can therefore mean "running revision 3's configuration". Read the DESCRIPTION
column, or diff `helm get manifest --revision`.

Rollback doesn't undo things outside the manifest: data written by a migration hook, a CRD
change, a Secret created by a controller.

### Uninstall

`helm uninstall` deletes every object in the current manifest (except those annotated
`helm.sh/resource-policy: keep`), then all revision records. `--keep-history` keeps the
records with status `uninstalled`, so `helm rollback` can bring the release back. Uninstall
never deletes the namespace, and never deletes CRDs installed from a chart's `crds/` directory.

### Debugging a failed release

1. `helm history [release]`: which revision failed, and the DESCRIPTION (`context deadline
   exceeded` means `--wait` timed out; anything else is usually the API server's error).
2. `helm status [release]` and `helm get values --revision N` for the failed and the last good
   revision: what changed in the input?
3. `helm get manifest --revision N` for both, diffed: what changed in the output?
4. Then ordinary Kubernetes debugging on the objects that changed: `kubectl rollout status`,
   `kubectl describe` (events!), `kubectl logs --previous`.

A timeout is almost never a Helm problem: it's a pod that never became Ready, and the reason
is in its events.

### Helm 3 and Helm 4

Helm 4 (released late 2025) keeps the chart format (`apiVersion: v2`) and the commands in this
module. The differences you'll notice:

| Helm 3 | Helm 4 |
|---|---|
| client-side three-way merge | server-side apply for new releases; existing releases keep their method (`--server-side` to choose) |
| `--atomic` | `--rollback-on-failure` (old flag deprecated) |
| `--force` | `--force-replace` (old flag deprecated) |
| `--post-renderer` takes an executable | `--post-renderer` takes a post-renderer **plugin** name |
| plugins: `plugin.yaml` + any executable | new plugin types and an optional WebAssembly runtime; most Helm 3 plugins still work |

Run `helm version` before you copy flags from a runbook.

## Try it

You need the k3d `practice` cluster and Helm. `helm create` scaffolds a chart that runs
`nginx:1.16.0`.

```bash
kubectl config use-context k3d-practice
cd "$(mktemp -d)"
helm create demo
kubectl create namespace l01-try
helm install demo ./demo -n l01-try --wait
```

**1. Find the release state.**

```bash
kubectl -n l01-try get secrets -l owner=helm --show-labels
kubectl -n l01-try get secret sh.helm.release.v1.demo.v1 -o jsonpath='{.data.release}' \
  | base64 -d | base64 -d | gunzip | jq '{name, version, status: .info.status, values: .config}'
```

`values` is `null`: you supplied nothing.

**2. Watch values (not) stick.**

```bash
helm upgrade demo ./demo -n l01-try --set replicaCount=2
helm upgrade demo ./demo -n l01-try                         # no values given: reused
kubectl -n l01-try get deploy demo -o jsonpath='{.spec.replicas}{"\n"}'     # 2
helm upgrade demo ./demo -n l01-try --set podLabels.tier=web # some values given: not reused
kubectl -n l01-try get deploy demo -o jsonpath='{.spec.replicas}{"\n"}'     # 1
helm get values demo -n l01-try --revision 2
```

**3. Fail an upgrade, then roll back.**

```bash
helm upgrade demo ./demo -n l01-try --set image.tag=no-such-tag --wait --timeout 20s
helm history demo -n l01-try
kubectl -n l01-try get pods            # the new pod in ImagePullBackOff, the old one still Ready
helm rollback demo 4 -n l01-try --wait
helm history demo -n l01-try           # revision 6: "Rollback to 4"
```

The failed revision 5 stayed in history, and `--wait` left its broken pod in place until the
rollback.

**4. Render without a cluster, and dry-run against one.**

```bash
helm template demo ./demo --show-only templates/service.yaml
helm upgrade demo ./demo -n l01-try --dry-run=server | head -5
helm status demo -n l01-try -o json | jq -r .info.status    # still deployed: nothing changed
```

**5. Uninstall with history, and come back.**

```bash
helm uninstall demo -n l01-try --keep-history
helm list -n l01-try --uninstalled
helm rollback demo 6 -n l01-try
helm history demo -n l01-try | tail -2
```

**Clean up:**

```bash
helm uninstall demo -n l01-try
kubectl delete namespace l01-try
```

## Common mistakes

- **Uninstalling to fix a stuck release.** It deletes the history and the running objects.
  Roll back, or remove the pending record after checking nothing is running.
- **A one-off `--set` in production.** The next pipeline run uses its values file and the
  setting silently disappears. `helm get values --revision N` shows where it came from.
- **Expecting `helm upgrade` with no flags to reset values.** It reuses the last ones.
- **Short `--timeout` with `--wait` or `--atomic`.** Slow image pulls become failed or
  rolled-back releases. Five to ten minutes is normal for real services.
- **Treating `--atomic` as safety.** It turns a failed deploy into a silent non-deploy. Alert on
  failed releases either way.
- **Forgetting `-n`.** `Error: release: not found` usually means the wrong namespace.
- **Piping `--dry-run` output into `kubectl apply`.** It isn't pure YAML. Use `helm template`.
- **`kubectl edit` on Helm-managed objects.** Some edits are overwritten on the next upgrade,
  others survive forever, depending on whether the chart sets the field. Change the chart.

## AWS ↔ GCP

Helm itself is identical on GKE and EKS. What differs is around it:

| Need | GKE | EKS |
|---|---|---|
| Where charts are stored | Artifact Registry (OCI), see [l03](../l03-dependencies-and-oci/) | ECR (OCI) |
| GitOps that renders charts | Config Sync (`RootSync`/`RepoSync` with a Helm source), or Argo CD | Argo CD or Flux |
| Things that make charts fail at install | Autopilot rejects privileged pods, host paths and some capabilities; Warden admission blocks pods that break those rules | mostly IAM: IRSA or Pod Identity annotations on service accounts |
| Workload identity in values | `iam.gke.io/gcp-service-account` annotation on the ServiceAccount | `eks.amazonaws.com/role-arn` annotation |

## Check yourself

1. Which steps of `helm upgrade` run before anything in the cluster changes, and which
   command lets you stop after them?
2. A colleague ran `helm install api ./chart --set replicas=5` last month. Today the pipeline
   runs `helm upgrade api ./chart -f prod.yaml`. How many replicas will there be, and how do
   you prove where the 5 came from?
3. A release is `pending-upgrade` and nobody is deploying. What happened, and what are two
   safe ways out?
4. `helm history` shows revision 9 `deployed` with description `Rollback to 6`. What is
   running?
5. Why can a password passed with `--set db.password=...` be read by someone who can't read
   the application's Secret?
6. What does `--atomic` buy you, and what does it cost?

<details>
<summary>Answers</summary>

1. Loading the chart, computing and validating values, rendering, and parsing objects. They run
   on the client. `helm template` (or a client-side `--dry-run`) stops after them.
2. The chart's default: `-f prod.yaml` means the earlier `--set` is not reused (unless
   `prod.yaml` sets it). `helm get values api --revision 1` shows the 5 was user-supplied
   on the install.
3. A Helm process wrote the pending record and died before recording the outcome. After
   making sure no helm process is still running: `helm rollback` to the last good revision, or
   delete the pending revision's Secret and upgrade again.
4. Revision 6's manifest, applied as revision 9.
5. The release record (a Secret owned by Helm in the namespace) stores the user-supplied
   values for every revision. Anyone with read access to Secrets in that namespace can
   decode it. Access to the app's Secret is irrelevant.
6. An automatic rollback when the upgrade fails or times out, so production is left on the
   last good version. It costs evidence (the failed pods are replaced), it can hide a failed
   deploy behind a "working" service, and the rollback can itself fail.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a release stuck after a killed upgrade, a
failed rollout to find the cause of, and a value that was never in the pipeline's values
file. Get 1.1 out without losing the history.

## Further reading

- _Learning Helm_ (Butcher, Farina & Dolitsky), ch. 2 "Using Helm" (installs, upgrades,
  values) and ch. 3 "Beyond the Basics with Helm" (the install stages, release records,
  statuses, rollback, `--wait` and `--atomic`).
- _Cloud Native DevOps with Kubernetes_, 2nd ed. (Domingus & Arundel), ch. 12 "Deploying
  Kubernetes Applications".
- Helm docs: [helm upgrade](https://helm.sh/docs/helm/helm_upgrade/),
  [helm rollback](https://helm.sh/docs/helm/helm_rollback/),
  [Changes since Helm 2, including three-way merges](https://helm.sh/docs/faq/changes_since_helm2/),
  [Helm 4 overview](https://helm.sh/docs/overview/).
