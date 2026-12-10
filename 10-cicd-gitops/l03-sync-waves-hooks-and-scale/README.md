# l03 Sync waves, hooks and Argo CD at scale

By the end you can control the order Argo CD applies things in (phases, waves, hooks), run a
database migration safely as part of a sync, bootstrap a whole cluster from one Application
(app-of-apps), generate Applications from git with ApplicationSets, write a health check for
a custom resource, and explain how Argo CD knows which objects belong to which Application.

## Why it matters on a platform team

A real cluster isn't one Application; it's dozens: CRDs, operators, platform config, then
services, many of which depend on something earlier being *ready*, not just *applied*. The
day a cluster has to be rebuilt (a region move, a disaster, a new environment), the bootstrap
either converges from one root object or it turns into an afternoon of syncing things by hand
in the right order. Platform teams own that bootstrap and the patterns every service uses for
migrations.

## Concepts

### Inside one sync: phases and waves

A sync runs in **phases**: `PreSync`, then `Sync`, then `PostSync`. Normal resources belong to
`Sync`. If any phase fails, the later phases don't run, and the `SyncFail` phase runs instead.
(`PostDelete` hooks run after an Application is deleted.)

Within each phase, resources are grouped by **sync wave**, an integer from the annotation
`argocd.argoproj.io/sync-wave` (default `0`, negative allowed, written as a string). Argo CD
applies the lowest wave, **waits until everything in it is healthy**, then moves on.
Within a wave it applies in a fixed kind order (namespaces, then service accounts, config maps
and secrets, CRDs, RBAC, services, then workloads...) and then by name, but without waiting
between them.

So the order for one sync is: phase → wave → kind → name, and only the wave boundaries wait
for health. Two consequences:

- **Waves are only as good as health checks.** A Deployment without a readiness probe is
  "healthy" as soon as its pods start; the next wave starts against a service that isn't
  listening yet. A resource kind with no health check (many CRDs) counts as healthy at once.
- **A wave that never gets healthy stops the sync there.** A Deployment whose pods can't start
  because the ConfigMap they need is in a *later* wave waits forever; the operation stays
  `Running` with `waiting for healthy state of apps/Deployment/...`.

CRDs are a special case of ordering: dry-run validation of a custom resource fails if its CRD
isn't in the cluster yet (`the server could not find the requested resource`). Argo CD skips
that dry-run when the CRD is part of the **same** sync, but not when it comes from another
Application. Put the CRD in an earlier wave (or an earlier Application), or mark the custom
resource with `argocd.argoproj.io/sync-options: SkipDryRunOnMissingResource=true` and give the
Application a retry policy so it converges once the CRD appears.

### Hooks

A **hook** is a resource (almost always a Job or a Pod) annotated with
`argocd.argoproj.io/hook: PreSync | Sync | PostSync | SyncFail | PostDelete`. Hooks run during
their phase, are not part of the Application's normal diff, and a failing hook fails the phase.

The classic use is a database migration that must finish before the new version starts:

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: orders-migrate
  annotations:
    argocd.argoproj.io/hook: PreSync
    argocd.argoproj.io/hook-delete-policy: BeforeHookCreation
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: migrate
          image: registry.example.com/orders-migrations@sha256:...
          args: ["up"]
```

Every sync runs `PreSync` first, so the migration runs before the new Deployment is applied;
if it fails, the Deployment is never touched and `SyncFail` hooks (an alert, a cleanup) run.
Smoke tests and notifications go in `PostSync`.

**Delete policies** (`argocd.argoproj.io/hook-delete-policy`, comma-separated):

| Policy | When the hook object is deleted |
|---|---|
| `BeforeHookCreation` (default) | just before the next sync creates it again: the last run stays inspectable |
| `HookSucceeded` | as soon as it succeeds (logs go with it) |
| `HookFailed` | as soon as it fails |

A hook with a fixed name and no policy that deletes it would hit "already exists" next time;
`BeforeHookCreation` (or `metadata.generateName`) is what makes it run again on every sync.
Migrations must be **idempotent**: a sync can be retried, and the hook runs on *every* sync,
even one that only changed a label.

Waves vs hooks for ordering: a plain Job in wave `-1` also runs before wave `0`, but only when
the Job object is created or changed. Jobs are immutable once created, so on later syncs it
either doesn't run again or fails to update. Use a hook for "every release".

### App-of-apps

An Application can deploy anything, including other Applications. The **app-of-apps**
pattern is one root Application pointing at a directory of Application manifests:

```
bootstrap/root.yaml          kubectl apply this once
apps/
  cert-manager.yaml          Application, sync-wave "-2"
  platform-crds.yaml         Application, sync-wave "-1"
  platform-config.yaml       Application, sync-wave "0"
  services.yaml              ApplicationSet, sync-wave "1"
```

Waves on the child Applications order them, because the root's sync waits for each wave to be
healthy, and an Application's health is the health of what it deployed. One catch: Argo CD
stopped shipping a health check for the `Application` kind itself in 1.8, so out of the box a
child Application counts as healthy as soon as it exists and the waves order nothing. The
docs give a short Lua check to restore it (`resource.customizations.health.argoproj.io_Application`
in `argocd-cm`); the `course-argo` cluster has it installed.

Deleting the root, with the resources finalizer, deletes every child and (if they have the
finalizer too) everything they deployed. That's what makes the root a clean way to rebuild,
and a large blast radius. Protect it with RBAC and keep it in a project that only platform
admins can touch.

### ApplicationSets

An **ApplicationSet** generates Applications from a template and one or more **generators**.
[09 l04](../../09-managed-kubernetes-cloud/l04-multi-region-and-fleet/) covered the cluster
generator and RollingSync; here are the others you'll meet most:

- **List**: a fixed list of parameter sets in the ApplicationSet itself.
- **Git directories**: one parameter set per directory matching a path glob.
  `{{.path.path}}` is the full path (`services/cart`), `{{.path.basename}}` the last element
  (`cart`), `{{index .path.segments 1}}` any element. Exclude entries remove matches:

  ```yaml
  generators:
    - git:
        repoURL: https://git.example.com/platform/deploy-config.git
        revision: main
        directories:
          - path: services/*
          - path: services/experimental-*
            exclude: true
  ```

- **Git files**: one parameter set per JSON/YAML file matched (for example
  `clusters/*/config.json`), with the file's keys as parameters.
- **Matrix**: the cartesian product of two generators: every cluster × every app directory.
- **Merge**: combine generators by a key, overriding fields.

Things that bite: a template name without a per-item parameter (every item renders the same
name, and the controller refuses to create duplicates: `contains applications with duplicate
name`); a namespace built from `.path.path`, which contains a `/` and isn't a valid namespace;
directories that aren't apps (templates, docs) matching the glob. The ApplicationSet's
`status.conditions` says which.

ApplicationSets don't order the Applications they generate. When order matters across them,
use RollingSync (09 l04), app-of-apps waves, or make each app tolerate the others being late
(retries).

### Health checks for custom resources

Argo CD knows how healthy a Deployment is. For a custom resource it only knows if it has a
check: many popular CRDs have built-in Lua checks; for your own, add one in `argocd-cm`:

```yaml
data:
  resource.customizations.health.course.example.com_FeatureFlag: |
    hs = {status = "Progressing", message = "waiting for the flag controller"}
    if obj.status ~= nil and obj.status.conditions ~= nil then
      for _, c in ipairs(obj.status.conditions) do
        if c.type == "Ready" and c.status == "True" then
          hs.status = "Healthy"; hs.message = c.message or ""
        elseif c.type == "Ready" and c.status == "False" then
          hs.status = "Degraded"; hs.message = c.message or ""
        end
      end
    end
    return hs
```

The key is `resource.customizations.health.<group>_<Kind>`. The script gets the live object as
`obj` and returns a table with `status` (`Healthy`, `Progressing`, `Degraded`, `Suspended`)
and `message`. Without a check, a custom resource is treated as healthy the moment it exists,
so a wave after it doesn't wait for anything.

### Resource tracking: how Argo CD knows what's its own

Argo CD marks every object it applies so it can find it again (for the diff, for pruning):

- **Annotation tracking** (the default since Argo CD 3.0): `argocd.argoproj.io/tracking-id:
  <app>:<group>/<kind>:<namespace>/<name>`. Precise: an object copied by another tool or
  controller doesn't carry a matching ID.
- **Label tracking** (the old default): `app.kubernetes.io/instance: <app>`. Labels are copied
  to child objects and by other tools (Helm sets the same label), so Argo CD can end up
  claiming, or pruning, things it never created. Label values are also limited to 63
  characters.
- `annotation+label` sets both, for tools that select on the label.

It's set cluster-wide in `argocd-cm` (`application.resourceTrackingMethod`). Two Applications
that render the same object fight over it; `FailOnSharedResource=true` turns that into a sync
error instead of silent flip-flopping.

## Try it

On the `course-argo` cluster (`../lib-argo/course-argo.sh up`), watch waves and a hook happen
in order:

```bash
K="kubectl --context k3d-course-argo"
GIT=~/.local/state/course-argo/git
git init -q --bare -b main $GIT/try-l03.git
git clone -q $GIT/try-l03.git /tmp/try-l03 && cd /tmp/try-l03 && mkdir waves
cat > waves/all.yaml <<'YAML'
apiVersion: batch/v1
kind: Job
metadata:
  name: pre
  annotations: {argocd.argoproj.io/hook: PreSync, argocd.argoproj.io/hook-delete-policy: BeforeHookCreation}
spec:
  template:
    spec:
      restartPolicy: Never
      containers: [{name: c, image: busybox:1.37.0, command: ["sh", "-c", "sleep 5"]}]
---
apiVersion: v1
kind: ConfigMap
metadata: {name: second, annotations: {argocd.argoproj.io/sync-wave: "1"}}
data: {k: v}
---
apiVersion: v1
kind: ConfigMap
metadata: {name: first, annotations: {argocd.argoproj.io/sync-wave: "-1"}}
data: {k: v}
YAML
git add . && git commit -qm waves && git push -q origin main
$K apply -f - <<'YAML'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: try-waves, namespace: argocd}
spec:
  project: default
  source: {repoURL: "git://git.course-git.svc.cluster.local/try-l03.git", targetRevision: main, path: waves}
  destination: {server: "https://kubernetes.default.svc", namespace: try-waves}
  syncPolicy: {automated: {}, syncOptions: [CreateNamespace=true]}
YAML
```

After half a minute, compare creation times and the sync result:

```bash
$K -n try-waves get job,configmap -o custom-columns=KIND:.kind,NAME:.metadata.name,CREATED:.metadata.creationTimestamp
$K -n argocd get application try-waves \
  -o jsonpath='{range .status.operationState.syncResult.resources[*]}{.syncPhase}{"\t"}{.kind}/{.name}{"\t"}{.hookPhase}{"\n"}{end}'
```

Expect the Job first, about five seconds before `first`, then `second`. Swap the waves, push,
and look again: the hook still runs first. Clean up: `$K -n argocd delete application
try-waves; $K delete ns try-waves; rm -rf /tmp/try-l03 $GIT/try-l03.git`.

## Common mistakes

- **Waves without readiness probes**, so later waves start against things that aren't ready.
- **A dependency in a later wave than its consumer**: the sync waits forever on the consumer.
- **CRD and custom resources in different Applications with no ordering**: the custom
  resources' Application fails dry-run and, without retry, stays failed until the next commit.
- **Migrations as plain resources** instead of hooks: they race the Deployment on the first
  sync and never run again after that.
- **Hooks that aren't idempotent.** They run on every sync, including retries.
- **App-of-apps without the Application health check**: child waves don't wait.
- **ApplicationSet names or namespaces without a per-item parameter**, or from `.path.path`.
- **A glob that matches directories that aren't apps** (templates, docs, `_shared`).
- **Deleting the root to "restart" something** in production.

## AWS ↔ GCP

Nothing here is cloud-specific. The cloud parts of a bootstrap are what the root deploys
first: on GKE, Config Connector or Crossplane CRDs and the Workload Identity annotations for
platform add-ons; on EKS, the AWS Load Balancer Controller, Karpenter and their IAM roles
(IRSA / Pod Identity), usually created by Terraform before Argo CD's root is applied.

## Check yourself

1. In one Application: a PreSync Job (wave 0), a ConfigMap (wave 2), a Deployment (wave 1) and
   a PostSync Job (wave -5). In what order do they run, and where does Argo CD wait?
2. A migration Job is a plain resource in wave `-1`. It ran fine on the first release. What
   happens on the second release, which changes only the Deployment's image?
3. Your app-of-apps gives the database Application wave 1 and the API Application wave 2, but
   the API keeps starting before the database is up. Name two causes.
4. An ApplicationSet with a git directory generator on `apps/*` reports `contains applications
   with duplicate name`. What's wrong with the template?
5. Why might Argo CD prune a ConfigMap it never created when label tracking is used?
6. Your custom resource `Cache` has no health check. A Deployment in the next wave depends on
   it being ready. What happens during a sync?

<details>
<summary>Answers</summary>

1. PreSync Job, then the Sync phase: Deployment (wave 1), wait for it to be healthy,
   ConfigMap (wave 2), then PostSync Job. Waves apply within their phase, so the PostSync Job's
   wave -5 only orders it among PostSync resources. Argo CD waits at the end of each phase and
   each wave for health (Job completion counts).
2. The Job object hasn't changed, so Argo CD doesn't apply it again: the migration doesn't
   run. If its spec did change, the apply would fail because a Job's template is immutable.
   Make it a PreSync hook with `BeforeHookCreation`.
3. The Application health check isn't installed, so child Applications are healthy as soon as
   they exist; or the database has no readiness probe, so its Application is healthy before
   the database accepts connections.
4. The template's `metadata.name` doesn't include a per-directory parameter such as
   `{{.path.basename}}`, so every directory renders the same name.
5. Because label tracking matches on `app.kubernetes.io/instance`, which other tools (Helm,
   copies made by controllers) also set; an object carrying that label with the app's name
   looks like it belongs to the app, and if it isn't in git, prune deletes it.
6. It's treated as healthy as soon as it's created, so the next wave starts immediately and
   the Deployment may start before the cache is ready. Add a Lua health check for it.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a cluster bootstrap (app-of-apps plus an
ApplicationSet) that doesn't converge, and once it does, converges in the wrong order. Fix it
so one `kubectl apply` of the root brings everything up, correctly ordered. Graded by a
bootstrap from scratch on the `course-argo` cluster.

## Further reading

- *Argo CD: Up and Running*, Block and Hernandez (O'Reilly, 2025): Ch 5 (sync phases, waves,
  hooks), Ch 7 (cluster management and ApplicationSet generators), Ch 10 (applications at
  scale: app-of-apps with waves, Lua health checks, progressive syncs), Ch 13 (operating
  Argo CD).
- Sync phases and waves: <https://argo-cd.readthedocs.io/en/stable/user-guide/sync-waves/>
- Resource hooks: <https://argo-cd.readthedocs.io/en/stable/user-guide/resource_hooks/>
- Cluster bootstrapping (app of apps):
  <https://argo-cd.readthedocs.io/en/stable/operator-manual/cluster-bootstrapping/>
- ApplicationSet git generator:
  <https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Generators-Git/>
- ApplicationSet matrix generator:
  <https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Generators-Matrix/>
- Progressive syncs: <https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Progressive-Syncs/>
- Resource health and custom Lua checks:
  <https://argo-cd.readthedocs.io/en/stable/operator-manual/health/>
- Resource tracking: <https://argo-cd.readthedocs.io/en/stable/user-guide/resource_tracking/>
