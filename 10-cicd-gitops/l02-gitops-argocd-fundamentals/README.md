# l02 GitOps and Argo CD fundamentals

By the end you can explain what GitOps promises and what it costs, name the Argo CD
components and what each one does during a sync, write an Application and an AppProject, tell
sync status from health status, choose sync policies and options deliberately, and find out
why an Application is OutOfSync when "nothing changed".

## Why it matters on a platform team

On a GitOps platform, nobody runs `kubectl apply` against production; a controller does, from
git, all the time. When it works, every change is reviewed, auditable and revertible. When it
doesn't, the symptoms are specific to the controller: applications that are OutOfSync forever,
syncs that fight another controller, a tenant's app refused by a project rule. Platform
engineers are the ones paged for those, and the ones who write the AppProjects that keep one
team's change out of another team's namespace.

## Concepts

### GitOps in four principles

The OpenGitOps project defines GitOps by four properties of a system:

1. **Declarative.** The desired state is described (manifests, charts, overlays), not
   scripted as steps.
2. **Versioned and immutable.** That description lives in a store that keeps every version
   (git), so any past state can be named and restored.
3. **Pulled automatically.** Agents in or near the cluster fetch the desired state. Nothing
   outside pushes into the cluster.
4. **Continuously reconciled.** Agents keep comparing actual state with desired state and act
   on the difference, not only when someone runs a pipeline.

What you gain: git history is the change log, a revert is a rollback, the cluster can be
rebuilt from the repository, and the CI system no longer needs cluster credentials. What you
pay: a second repository (or directory) to keep in step with the code, a controller that has
broad rights in every cluster it manages, and a new class of failure where git and the cluster
disagree for reasons that aren't in git.

Most teams keep **application code** and **deployment configuration** in separate
repositories (or at least separate paths). CI builds and pushes the image, then changes the
image reference in the config repository; the GitOps controller does the rest. That's the
promotion step from [l01](../l01-pipeline-design/).

### Argo CD's moving parts

Argo CD is a set of controllers and servers, normally in the `argocd` namespace:

| Component | Kind | What it does |
|---|---|---|
| `argocd-repo-server` | Deployment | Clones git (or pulls Helm charts / OCI), caches them, and **renders** manifests: plain YAML, Kustomize, Helm, plugins. A render that fails or is slow points here. |
| `argocd-application-controller` | StatefulSet | The reconciler. For each Application it asks the repo server for desired manifests, reads live state through the Kubernetes API (it keeps a watch-based cache of every managed cluster), diffs them, sets sync and health status, and runs syncs. Sharded across replicas by cluster when you run more than one. |
| `argocd-server` | Deployment | The API (gRPC and REST) behind the UI and the `argocd` CLI, and the place Argo CD's own RBAC is enforced. Not needed for reconciliation. |
| `argocd-redis` | Deployment | A cache (rendered manifests, app state). Losing it costs time, not data. |
| `argocd-dex-server` | Deployment | Optional SSO bridge to identity providers (GitHub, LDAP, SAML) that Argo CD doesn't talk to directly. |
| `argocd-applicationset-controller` | Deployment | Turns ApplicationSets into Applications (l03, and 09 l04). |
| `argocd-notifications-controller` | Deployment | Sends messages on events (sync failed, health degraded). |

Argo CD stores no state of its own beyond Kubernetes objects: Applications, AppProjects,
ApplicationSets, and the ConfigMaps and Secrets that configure it (`argocd-cm`,
`argocd-rbac-cm`, repository and cluster Secrets). Back those up and you can rebuild it.

One reconcile, in order: the controller notices the Application is due (every
`timeout.reconciliation`, about three minutes by default, or on a webhook or refresh
annotation) → asks the repo server for manifests at the target revision → the repo server
resolves the branch to a commit, renders, returns → the controller diffs them against its
cache of live objects → it writes `status.sync`, `status.health` and `status.resources` on the
Application → if automated sync is on and there's a difference, it starts a sync operation,
recorded in `status.operationState`.

### The Application

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: payments-api
  namespace: argocd                 # Applications live in Argo CD's namespace
  finalizers:
    - resources-finalizer.argocd.argoproj.io   # deleting the app deletes what it deployed
spec:
  project: payments                 # the AppProject that limits it
  source:
    repoURL: https://git.example.com/platform/deploy-config.git
    targetRevision: main            # branch, tag or commit
    path: apps/payments-api/overlays/staging
  destination:
    server: https://kubernetes.default.svc     # or name: in-cluster
    namespace: payments              # default namespace for namespaced objects
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
```

`destination.namespace` fills in the namespace only for objects that don't set one
themselves. Without the finalizer, deleting the Application leaves everything it deployed
running.

### Projects: what a tenant may do

Every Application belongs to an **AppProject**. A project limits:

- `sourceRepos`: which repositories its apps may use.
- `destinations`: which clusters and namespaces they may deploy to (globs allowed, `!` to
  deny).
- `clusterResourceWhitelist` / `clusterResourceBlacklist`: which cluster-scoped kinds
  (Namespace, ClusterRole, CRD...) they may create. **Default for a new project: none.**
- `namespaceResourceBlacklist` / `namespaceResourceWhitelist`: which namespaced kinds. A common
  rule is that tenants can't create ResourceQuota, LimitRange or NetworkPolicy, because those
  are the platform team's guardrails *on* the tenant.
- `roles`: project-scoped Argo CD permissions (for example, a CI token that may only sync apps
  in this project).

The built-in `default` project allows everything, which is why every tenant should have its
own project and `default` should be locked down. The errors are explicit:

```
application destination server 'https://kubernetes.default.svc' and namespace 'team-b' do not match any of the allowed destinations in project 'team-a'
resource :ResourceQuota is not permitted in project team-a
```

When a tenant's sync is refused, the right fix is usually in the tenant's manifests, not in
the project. Loosening the project to make an error go away gives that team (and anyone who
can push to their repository) the new power for everything they deploy from then on.

Projects decide what Argo CD will do *on a tenant's behalf*. What Argo CD *can* do is set by
the Kubernetes RBAC of its controller's service account, which in a default install is
cluster-admin. Two different layers; both matter.

### Sync status and health status

Two independent answers:

- **Sync status:** does the live state match git? `Synced`, `OutOfSync`, or `Unknown` (Argo CD
  couldn't work out the desired state, often a render or repository error, or a project
  refusing the destination).
- **Health status:** is what's running working? `Healthy`, `Progressing`, `Degraded`,
  `Suspended`, `Missing` (in git, not in the cluster). Argo CD has built-in health checks for
  core kinds (a Deployment is Progressing until its rollout completes, Degraded if it exceeds
  its progress deadline) and Lua checks for many CRDs.

`Synced` + `Degraded` means git was applied faithfully and the result is broken: fix git.
`OutOfSync` + `Healthy` means things work but don't match git: find out what changed them.

### Syncing: manual, automated, prune, self-heal

- **Manual** (no `automated`): Argo CD shows the diff and waits for someone to sync. Good for
  previewing changes and for environments where a person chooses the moment.
- **Automated**: when git changes, Argo CD syncs. Only when *git* changes: by default it won't
  re-sync the same commit after a failed sync, which is why a broken sync can sit there until
  the next commit.
- **`prune: true`**: objects that Argo CD manages but are no longer in git are deleted. Off by
  default, so deleting a file leaves its object running (shown as "requires pruning").
- **`selfHeal: true`**: when the *live* state drifts (someone ran `kubectl edit`), Argo CD
  syncs it back, without a new commit. Off by default.
- **Retries**: a failed sync is retried with backoff (`syncPolicy.retry`). While an operation
  is running or retrying, it keeps using the commit it started with; a newer commit waits until
  that operation ends (or someone terminates it).

Useful **sync options** (`syncPolicy.syncOptions`, or per resource with the annotation
`argocd.argoproj.io/sync-options`):

| Option | Effect |
|---|---|
| `CreateNamespace=true` | Create the destination namespace if it's missing. The project must allow the `Namespace` kind. |
| `ServerSideApply=true` | Apply with server-side apply: no `last-applied-configuration` annotation (so no size limit), and field ownership is tracked per manager. |
| `PruneLast=true` | Prune after everything else is applied and healthy. |
| `ApplyOutOfSyncOnly=true` | Apply only the objects that differ; big apps sync faster. |
| `RespectIgnoreDifferences=true` | Also leave ignored fields alone during a sync, not just in the diff. |
| `Prune=false` (per resource) | Never prune this object (a PVC with data). |

### Why an app is OutOfSync when nothing changed

Argo CD compares what git renders with what the cluster holds. Anything in the cluster that
legitimately differs from git shows as OutOfSync. The usual causes:

- **Another controller owns the field.** An HPA sets `spec.replicas` on its Deployment. If git
  also sets `replicas`, they fight: the HPA scales, the diff appears, self-heal puts git's
  value back, the HPA scales again. Fix: leave `replicas` out of the manifest when an HPA owns
  it (with care: removing it from a client-side-applied object resets it to the default once),
  or tell Argo CD to ignore that field.
- **The API server fills in or rewrites a value you set.** If the manifest sets a field to a
  value the server replaces (an empty string for a field the server assigns, for example), the
  live object never matches. Argo CD already normalizes most defaulting and quantity formats,
  so these are rarer than they used to be, and they're always visible in the diff.
- **Mutating admission webhooks** add sidecars, labels or annotations. Argo CD's default diff
  ignores what webhooks would add only if you turn on server-side diff
  (`ServerSideDiff=true` compare option); otherwise, ignore those paths.
- **Generated values**: a Secret or certificate filled in by a controller.

To see which field: in the UI's diff view, with `argocd app diff <app>`, or by comparing
`status.resources` (which objects are OutOfSync) with `kubectl get -o yaml` of the live object.

`ignoreDifferences` tells Argo CD which paths don't count:

```yaml
spec:
  ignoreDifferences:
    - group: apps
      kind: Deployment
      jsonPointers: [/spec/replicas]
    - group: ""
      kind: Service
      jqPathExpressions: ['.spec.ports[] | select(.name == "metrics") | .nodePort']
  syncPolicy:
    syncOptions: [RespectIgnoreDifferences=true]
```

Prefer fixing the manifest when you can (don't declare a field someone else owns); ignore a
field only when git genuinely shouldn't decide it. Turning auto-sync off to make the flapping
stop hides the problem and leaves drift undetected.

## Try it

You need the `course-argo` cluster (see the [module README](../README.md#the-course-argo-cluster-l02-l04)).
From this lesson's directory:

```bash
../lib-argo/course-argo.sh up
K="kubectl --context k3d-course-argo"
$K -n argocd get pods            # match each pod to the table above
```

Make a repository Argo CD can read, with one small app in it:

```bash
GIT=~/.local/state/course-argo/git
git init -q --bare -b main $GIT/try-l02.git
git clone -q $GIT/try-l02.git /tmp/try-l02 && cd /tmp/try-l02
mkdir hello && $K create deployment hello --image=busybox:1.37.0 --replicas=2 \
    --dry-run=client -o yaml -- sleep 1d > hello/deploy.yaml
git add . && git commit -qm "hello" && git push -q origin main
```

Create an Application with no sync policy, and look at it:

```bash
$K apply -f - <<'YAML'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: try-hello, namespace: argocd}
spec:
  project: default
  source: {repoURL: "git://git.course-git.svc.cluster.local/try-l02.git", targetRevision: main, path: hello}
  destination: {server: "https://kubernetes.default.svc", namespace: try-hello}
  syncPolicy:
    syncOptions: [CreateNamespace=true]
YAML
$K -n argocd get application try-hello -w      # OutOfSync / Missing: nothing applied yet
```

Sync it by hand. No CLI needed: an operation is just a field on the Application. Note that
an operation you write yourself carries its own sync options; it does not read
`spec.syncPolicy.syncOptions` (leave `CreateNamespace=true` out and the sync fails with
`namespaces "try-hello" not found`):

```bash
$K -n argocd patch application try-hello --type merge \
  -p '{"operation":{"sync":{"revision":"main","syncOptions":["CreateNamespace=true"]}}}'
$K -n argocd get application try-hello          # Synced / Healthy
```

Now turn on automated sync with self-heal, cause drift, and watch it come back:

```bash
$K -n argocd patch application try-hello --type merge -p '{"spec":{"syncPolicy":{"automated":{"selfHeal":true}}}}'
$K -n try-hello scale deploy/hello --replicas=5
$K -n try-hello get deploy hello -w             # back to 2 within seconds
```

Then make it fight: add an HPA (minimum 3) for `hello` to the repository, push, and watch the
Application. What does `status.resources` say, and what does the Deployment's replica count
do? Clean up with `$K -n argocd delete application try-hello`, `$K delete ns try-hello`,
`rm -rf /tmp/try-l02 $GIT/try-l02.git`.

## Common mistakes

- **Fixing the symptom in the cluster.** `kubectl edit` on an Argo-managed object is undone by
  self-heal, or silently overwritten at the next sync. The fix goes in git.
- **No finalizer on the Application**, then deleting it and expecting the workload to go too.
- **Loosening the AppProject** (`destinations: '*'`, removing the blacklist) to make one
  refused sync pass.
- **`CreateNamespace=true` in a project that doesn't allow `Namespace`**: the sync retries
  with `resource :Namespace is not permitted in project`.
- **Turning off auto-sync to stop flapping.** The fight goes away from the screen, not from
  the cluster.
- **Reading `Synced` as "working".** Synced is about git; health is about running.
- **Waiting on a retrying sync after pushing the fix.** It keeps retrying the old commit;
  terminate the operation (`argocd app terminate-op <app>`; without the CLI, set the
  operation's phase to `Terminating`:
  `kubectl -n argocd patch application <app> --type merge -p '{"status":{"operationState":{"phase":"Terminating"}}}'`)
  or wait for the retries to run out.

## AWS ↔ GCP

Argo CD runs the same on any cluster. The cloud-specific parts are around it:

| | GCP | AWS |
|---|---|---|
| GitOps built into the platform | Config Sync (fleet feature, l04 of module 09) | EKS Capabilities for Argo CD (managed Argo CD), or self-managed |
| Argo CD pulling from a private registry/repo without keys | Workload Identity for the repo server's service account (Artifact Registry, Secure Source Manager) | IRSA / EKS Pod Identity for the repo server (ECR, CodeCommit) |
| Argo CD managing other clusters | GKE cluster credentials via Workload Identity Federation | EKS access entries for the Argo CD role, or IRSA |

## Check yourself

1. Which component would you look at first when (a) an Application shows `ComparisonError:
   failed to generate manifest`, (b) apps take minutes to notice changes, (c) the UI says
   permission denied?
2. An Application is `Synced` and `Degraded`. Another is `OutOfSync` and `Healthy`. What does
   each tell you, and where do you look first?
3. You delete `cronjob.yaml` from git. Auto-sync is on, prune is off. What happens to the
   CronJob, and how does the Application show it?
4. A team's sync fails with `resource :NetworkPolicy is not permitted in project team-a`.
   Who should change what?
5. Why does an HPA plus `replicas: 3` in git cause flapping only when self-heal is on, and what
   do you see when it's off?
6. You pushed a fix ten minutes ago, but the Application still shows the old commit in its
   operation message, "Retrying attempt #4". Why, and what can you do?

<details>
<summary>Answers</summary>

1. (a) The repo server: rendering failed (bad Kustomize/Helm, unreachable repo). (b) The
   application controller (reconciliation timeout, controller load, missing webhooks). (c) The
   API server and its RBAC (`argocd-rbac-cm`), or SSO.
2. Synced + Degraded: git was applied as written and the result doesn't work; look at the
   unhealthy resources (events, pod logs) and fix git. OutOfSync + Healthy: running fine but
   different from git; look at the diff to find who changed what.
3. The CronJob keeps running. The Application is OutOfSync and the CronJob is marked as
   requiring pruning. It goes when someone syncs with prune, or prune is turned on.
4. Usually the team: NetworkPolicies are the platform team's guardrails, so the manifest
   comes out of the team's repository (and if they need a policy, the platform team provides
   it). Removing NetworkPolicy from the project's blacklist would let every app in the project
   rewrite its own network rules.
5. With self-heal, Argo CD puts `replicas` back after each HPA change, so they alternate. With
   self-heal off, the HPA's value stays and the Application sits OutOfSync on that Deployment
   until the next sync, which resets replicas once more.
6. A sync operation that is retrying keeps using the commit it started with; newer commits
   wait. Terminate the running operation (CLI `argocd app terminate-op`, or the UI), or wait
   for the retry limit; then auto-sync picks up the new commit.

</details>

## The challenge

[challenge/README.md](challenge/README.md): four Applications of one team, all unhappy in
different ways. Fix them in git and in their Application specs, without giving the team's
project more than it needs. Graded on the `course-argo` cluster: everything Synced and Healthy
and staying that way for 60 seconds.

## Further reading

- *Argo CD: Up and Running*, Block and Hernandez (O'Reilly, 2025): Ch 2 (architecture and
  installation), Ch 5 (synchronizing applications: policies, options, ignoreDifferences),
  Ch 8 (multi-tenancy and AppProjects), Ch 9 (security).
- OpenGitOps principles: <https://opengitops.dev/>
- Argo CD architecture: <https://argo-cd.readthedocs.io/en/stable/operator-manual/architecture/>
- Application specification:
  <https://argo-cd.readthedocs.io/en/stable/user-guide/application-specification/>
- Projects: <https://argo-cd.readthedocs.io/en/stable/user-guide/projects/>
- Automated sync policy: <https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/>
- Sync options: <https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/>
- Diffing customization (ignoreDifferences):
  <https://argo-cd.readthedocs.io/en/stable/user-guide/diffing/>
- Diff strategies (server-side diff):
  <https://argo-cd.readthedocs.io/en/stable/user-guide/diff-strategies/>
- Resource health: <https://argo-cd.readthedocs.io/en/stable/operator-manual/health/>
