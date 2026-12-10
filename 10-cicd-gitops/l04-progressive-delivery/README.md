# l04 Progressive delivery with Argo Rollouts

By the end you can choose between rolling, blue/green and canary releases, build a canary with
Argo Rollouts that measures the new version and aborts on its own, tell a deploy from a
release (and where feature flags fit), promote a version between environments in a GitOps
repository without environment branches, and roll back with git.

## Why it matters on a platform team

Most outages start with a change. Tests catch what you thought of; production traffic finds
the rest. Progressive delivery limits how many users see a bad version and for how long, and
takes the human out of the "is it bad?" decision at 3 a.m. Platform teams provide the
machinery (the Rollouts controller, analysis templates wired to the metrics system, the
promotion flow in the config repository) so every service gets safe releases without
building its own.

## Concepts

### Rolling, blue/green, canary

- **Rolling update** (the Deployment default): replace pods a few at a time
  (`maxSurge`/`maxUnavailable`). Old and new run side by side briefly; the only gate is pod
  readiness. A version that passes its readiness probe but returns wrong answers rolls out to
  everyone. Rollback is another rolling update.
- **Blue/green:** run the new version (green) at full size next to the old (blue), test it,
  then switch all traffic at once by changing what the Service selects. Instant switch and
  instant switch-back, at the cost of double capacity during the release. All users move
  together, so a problem the tests missed hits everyone.
- **Canary:** send a small share of traffic to the new version, measure it against what
  "good" looks like, and widen in steps (5% → 25% → 50% → 100%) only while it stays good. A
  bad version is seen by a few users for a few minutes, then pulled. It needs metrics you
  trust and enough traffic for the numbers to mean something.

Without a traffic router (service mesh, ingress controller or Gateway API integration),
a canary's "weight" is approximated by the **ratio of pods**: with 4 replicas, 25% means one
canary pod behind the same Service. With a router, weight is exact and independent of pod
count.

### Argo Rollouts

Argo Rollouts is a controller and a set of CRDs that replace the Deployment's rollout logic:

- **Rollout**: looks like a Deployment (`replicas`, `selector`, `template`) plus a
  `strategy.canary` or `strategy.blueGreen`. It manages ReplicaSets itself, labelling pods
  with `rollouts-pod-template-hash`.
- **AnalysisTemplate**: how to measure a version: one or more metrics, each with a provider
  (Prometheus, Datadog, CloudWatch, a web endpoint, a Kubernetes Job...), a
  `successCondition` and/or `failureCondition`, an `interval`, a `count`, and limits
  (`failureLimit`, `inconclusiveLimit`, `consecutiveErrorLimit`).
- **AnalysisRun**: one execution of a template, created by the Rollout. Its phase
  (`Successful`, `Failed`, `Error`, `Inconclusive`) drives the rollout.

A canary Rollout:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Rollout
metadata:
  name: orders
spec:
  replicas: 10
  selector:
    matchLabels: {app: orders}
  template:
    metadata:
      labels: {app: orders}
    spec:
      containers:
        - name: orders
          image: registry.example.com/orders@sha256:...
  strategy:
    canary:
      stableService: orders          # Rollouts points its selector at stable pods
      canaryService: orders-canary   # ... and this one at canary pods only
      steps:
        - setWeight: 10
        - pause: {duration: 2m}
        - analysis:
            templates: [{templateName: http-error-rate}]
            args: [{name: service, value: orders-canary}]
        - setWeight: 50
        - pause: {duration: 5m}
```

How it runs: a change to the pod template creates a canary ReplicaSet; each `setWeight`
scales canary vs stable (or tells the traffic router); `pause` waits (no duration = wait for
a person to promote); an `analysis` step runs an AnalysisRun and waits for its result. After
the last step the canary becomes the new stable and the old ReplicaSet scales down. With
`canaryService`/`stableService`, Rollouts adds the pod-template-hash to those Services'
selectors, so you can measure canary pods on their own. That's how the analysis below
reaches only the new version.

Analysis can also run in the **background** for the whole rollout (`strategy.canary.analysis`,
starting at a chosen step), which catches problems that appear only under more traffic.

An AnalysisTemplate with the web provider, reading a JSON endpoint:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: AnalysisTemplate
metadata:
  name: http-error-rate
spec:
  args:
    - name: service
  metrics:
    - name: error-rate
      interval: 30s
      count: 5
      failureLimit: 1                      # a second failed measurement fails the run
      successCondition: result < 0.01
      provider:
        web:
          url: "http://metrics-gateway.example.svc/error-rate?service={{args.service}}"
          jsonPath: "{$.value}"
```

`result` is the value the `jsonPath` extracts. With Prometheus the same metric is a PromQL
query (`sum(rate(http_requests_total{service="orders-canary",code=~"5.."}[2m])) /
sum(rate(http_requests_total{service="orders-canary"}[2m]))`). The **job** provider runs a
Kubernetes Job and counts exit 0 as success: good for smoke tests.

### Abort, rollback, promote

- **Abort**: when an AnalysisRun fails (or someone aborts by hand), Rollouts scales the canary
  to zero and sends everything back to stable. The Rollout shows `status.abort: true`, phase
  `Degraded`, message `RolloutAborted`. Nothing is redeployed: stable pods never went away.
- Inconclusive results (neither condition matched) **pause** the rollout for a person to
  decide; measurement errors (endpoint down) count against `consecutiveErrorLimit` and then
  fail the run.
- **Promote** (`kubectl argo rollouts promote orders`) moves past a pause; `--full` skips the
  remaining steps.
- To **retry** an aborted version, `kubectl argo rollouts retry rollout orders`. Changing the
  pod template again (a new version) also starts a fresh rollout.

With Argo CD, the Rollout is just another resource in git. After an abort, git still names
the bad version: the cluster runs stable, Argo CD shows the Application `Degraded`, and the
Rollout won't try that version again by itself. The fix is to put git back:
**rollback by `git revert`** of the release commit (or a new commit with a good version).
That keeps git the source of truth and leaves an audit trail. Argo CD's own "rollback"
button syncs an old revision but leaves git pointing at the new one, and it needs automated
sync turned off to stick; treat it as an emergency lever, not the process.

### Deploy is not release: feature flags

A **deploy** puts code into production; a **release** exposes behaviour to users. Feature
flags separate the two: the new code path ships dark, and a flag service turns it on for 1%
of users, a region, or internal staff, with no deploy. Canaries protect against a bad
*build* (crashes, latency, error spikes); flags protect against a bad *feature* (wrong
behaviour that's technically healthy) and allow per-user targeting a canary can't. Use both;
clean up old flags, because every flag doubles a code path someone has to reason about.

### Promotion between environments in GitOps

The config repository holds every environment's desired state. Promotion is a commit that
copies a version from one environment to the next. Two layouts:

- **A branch per environment** (`dev`, `staging`, `prod` branches, each Application tracking
  one). It looks natural and works badly: merges between branches carry unrelated changes,
  environment-specific differences turn into merge conflicts, branches drift, and "what's
  different between staging and prod" is a git archaeology question. Generally considered an
  anti-pattern.
- **A directory per environment on one branch** (Kustomize overlays, Helm values per
  environment, 05 [l08](../../05-kubernetes-core/l08-config-packaging/)):

  ```
  apps/orders/base/                 deployment/rollout, service, analysis template
  apps/orders/overlays/staging/     kustomization.yaml: images: newTag/digest for staging
  apps/orders/overlays/prod/        kustomization.yaml: images: newTag/digest for prod
  ```

  Promotion is a pull request changing `overlays/prod` to the digest `overlays/staging`
  already runs; the diff is exactly the change, `main` always shows every environment, and
  reverting a promotion is reverting that commit. CI (or a tool like Argo CD Image Updater or
  Kargo) opens the promotion PR; a person or policy merges it.

### Choosing

| | Rolling | Blue/green | Canary |
|---|---|---|---|
| Extra capacity | a little (surge) | 2x during release | a little, or none with a router |
| Users exposed to a bad version | all, gradually | all, at once (after tests) | a few, briefly |
| Needs | readiness probes | a way to test green before switching | trustworthy metrics, enough traffic |
| Good for | internal services, low risk | stateful or session-sensitive cutovers, schema-locked releases | high-traffic user-facing services |

## Try it

On the `course-argo` cluster with Argo Rollouts (the challenge's `setup.sh` installs it, or
see `argo_install_rollouts` in `../lib-argo/common.sh`). A canary with a manual pause, driven
by hand:

```bash
K="kubectl --context k3d-course-argo"
$K create namespace try-ro
$K -n try-ro apply -f - <<'YAML'
apiVersion: argoproj.io/v1alpha1
kind: Rollout
metadata: {name: demo}
spec:
  replicas: 4
  selector: {matchLabels: {app: demo}}
  template:
    metadata: {labels: {app: demo}}
    spec:
      containers:
        - {name: demo, image: busybox:1.37.0, command: ["sh", "-c", "echo v1; sleep 1d"]}
  strategy:
    canary:
      steps:
        - setWeight: 25
        - pause: {}
        - setWeight: 75
        - pause: {duration: 10s}
YAML
$K -n try-ro get rollout demo -w        # Healthy once 4 pods run (first version skips steps)
```

Change the version and watch it stop at 25%:

```bash
$K -n try-ro patch rollout demo --type json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/command/2","value":"echo v2; sleep 1d"}]'
$K -n try-ro get rollout demo -o jsonpath='{.status.phase} {.status.message}{"\n"}'   # Paused CanaryPauseStep
$K -n try-ro get rs -L rollouts-pod-template-hash          # 3 stable pods, 1 canary
```

Without the `kubectl argo rollouts` plugin, the plugin's `promote` and `abort` are patches to
the Rollout's status and spec; with it: `kubectl argo rollouts -n try-ro promote demo` (on to
75%, then done after 10s) or `kubectl argo rollouts -n try-ro abort demo`. Without the plugin,
promote by clearing the pause:

```bash
$K -n try-ro patch rollout demo --subresource status --type merge -p '{"status":{"pauseConditions":null}}'
```

Clean up with `$K delete namespace try-ro`.

## Common mistakes

- **Analysis that can't fail.** A condition that's always true, a query that returns nothing
  (and counts as inconclusive or an error, not a failure), or a metric that measures all pods
  instead of the canary's.
- **Too little traffic for the numbers.** At 5% of a quiet service, a 1% error rate is one
  request.
- **Measuring too early.** Errors from cold caches and connection pools in the first minute,
  or real problems that only show after a few minutes: use a pause before analysis and enough
  `count`.
- **Expecting Argo CD to roll back** after an abort. Git still says the bad version; revert
  it.
- **Environment branches** for promotion.
- **Pause steps with no duration in an automated pipeline**: the release waits forever for a
  person.
- **A Deployment and a Rollout selecting the same pods** during a migration: both
  controllers fight over them. Scale the Deployment to zero (or use `workloadRef`).

## AWS ↔ GCP

| | GCP | AWS |
|---|---|---|
| Traffic splitting for exact canary weights | GKE Gateway (Gateway API weights), Cloud Service Mesh | ALB weighted target groups (AWS Load Balancer Controller), App Mesh, VPC Lattice |
| Managed progressive delivery | Cloud Deploy (canary and blue/green for GKE, with verification) | CodeDeploy (blue/green, canary for ECS and Lambda) |
| Metrics for analysis | Cloud Monitoring / Managed Service for Prometheus | CloudWatch, Amazon Managed Service for Prometheus |
| Feature flags | (third party, or Firebase Remote Config) | AppConfig feature flags |

Argo Rollouts has analysis providers for Prometheus (either cloud's managed Prometheus),
CloudWatch and Datadog, and traffic-router integrations for the AWS ALB and Gateway API.

## Check yourself

1. A new version passes readiness but returns 500s on one endpoint. What happens under a
   rolling update, blue/green with a smoke test, and a canary with error-rate analysis?
2. With 4 replicas and no traffic router, what does `setWeight: 10` actually do?
3. Your analysis query returns an empty result because the canary pods have no traffic yet.
   Does the rollout pass, fail, or something else?
4. A canary aborted. What do the Rollout, the pods, and the Argo CD Application look like
   now, and what's the GitOps way to finish the incident?
5. Why is a branch per environment a poor promotion model, and what replaces it?
6. When would you ship a change behind a feature flag instead of relying on the canary?

<details>
<summary>Answers</summary>

1. Rolling: it reaches every pod; someone has to notice and roll back. Blue/green: caught only
   if the smoke test hits that endpoint; otherwise everyone switches to the broken version at
   once. Canary: a small share of requests fail, the error rate crosses the threshold, the
   analysis fails and the rollout aborts automatically.
2. It scales the canary to the smallest pod count at or above 10% of 4, which is 1 pod (25% of
   the pods), and keeps the stable ReplicaSet so total capacity is maintained. Weight is
   approximate without a router.
3. Neither condition can be evaluated meaningfully: depending on the provider, an empty result
   is an error (counted against `consecutiveErrorLimit`) or inconclusive (pauses the rollout).
   Neither is a pass. Make sure the canary has traffic before measuring, and decide what "no
   data" should mean.
4. Rollout: `abort: true`, phase Degraded. Pods: all stable, canary scaled to zero. Argo CD:
   Synced (the spec matches git) but Degraded (the Rollout's health). Revert the release
   commit in the config repository (or commit a fixed version); Argo CD syncs it and the
   Rollout becomes Healthy.
5. Merges between branches carry unrelated changes, environment differences become merge
   conflicts, and branches drift so nobody can see the difference between environments.
   Directories (overlays) per environment on one branch: promotion is a small reviewed
   commit changing the next environment's image reference.
6. When the risk is behaviour rather than health (a new pricing rule, a UI change), when you
   need to target specific users, regions or tenants, or when you want to turn it off without
   a deploy. A canary only sees what metrics see.

</details>

## The challenge

[challenge/README.md](challenge/README.md): checkout is a plain Deployment managed by Argo CD.
Turn it into a canary Rollout whose analysis reads each build's error rate and aborts bad
releases on its own. The grader plays CI: it releases a bad version and then a good one, and
watches.

## Further reading

- *Cloud Native DevOps with Kubernetes*, Domingus and Arundel (O'Reilly, 2nd ed.), Ch 13
  "Development Workflow" (deployment strategies) and Ch 14 "Continuous Deployment in
  Kubernetes" (GitOps).
- *Argo CD: Up and Running*, Block and Hernandez (O'Reilly, 2025), Ch 10 (applications at
  scale) and Ch 12 (integrating CI with Argo CD).
- Argo Rollouts concepts: <https://argoproj.github.io/argo-rollouts/concepts/>
- Canary strategy: <https://argoproj.github.io/argo-rollouts/features/canary/>
- Analysis and progressive delivery: <https://argoproj.github.io/argo-rollouts/features/analysis/>
- Web metric provider: <https://argoproj.github.io/argo-rollouts/analysis/web/>
- Rollouts with Argo CD (health, rollback): <https://argoproj.github.io/argo-rollouts/FAQ/>
- Argo CD sync and rollback: <https://argo-cd.readthedocs.io/en/stable/user-guide/commands/argocd_app_rollback/>
- Kustomize images transformer: <https://kubectl.docs.kubernetes.io/references/kustomize/kustomization/images/>
- OpenFeature (vendor-neutral feature flag API): <https://openfeature.dev/>
