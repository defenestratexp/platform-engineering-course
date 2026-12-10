# l08 Configuration and packaging: ConfigMaps, Secrets, Helm, Kustomize

By the end you can get configuration into a pod the right way for how it changes, predict
when a config change reaches a running process and when it doesn't, and package an app with
Helm or Kustomize so that a config change rolls the pods on its own.

## Why it matters on a platform team

"I changed the config and nothing happened" and "the password is in a ConfigMap" are two of
the most common tickets a platform team sees, and both come from the same few mechanisms.
On top of that, every team ships through Helm charts or Kustomize overlays, often from a
shared base chart the platform team owns. Knowing what `helm upgrade` actually does, and how
a chart can hide a bug for months, is daily work.

## Concepts

### ConfigMaps and Secrets

A **ConfigMap** holds non-secret configuration as key/value pairs; a **Secret** holds
sensitive values the same way. They are separate kinds so that they can be treated
differently, not because Secrets are magic:

- Secret values are **base64-encoded** in the API (`data`), which is encoding, not encryption.
  `stringData` lets you write plain text; the API server encodes it.
- The difference is in handling: RBAC rules usually grant Secrets to far fewer people; the
  kubelet keeps Secret volumes in **tmpfs** (memory) on the node, never on disk; the API server
  can **encrypt** Secrets at rest in etcd ([l05](../l05-etcd-watches/)); audit and policy
  tools treat them specially. Put a password in a ConfigMap and you lose all of that, and
  anyone who can `kubectl get configmap` can read it.
- Both are limited to 1 MiB, because they live in etcd.

### Getting them into a pod: env or files

There are two ways to consume a ConfigMap or Secret, and they behave very differently when the
object changes:

| Method | Spec | When a change reaches the app |
|---|---|---|
| Environment variable | `env[].valueFrom.configMapKeyRef` / `secretKeyRef`, or `envFrom` | **never** for a running container; only a new container sees it |
| Volume (files) | `volumes[].configMap` / `secret`, mounted at a directory | the kubelet updates the files, anywhere from seconds to a minute or two later; the app must reread them |
| Volume with `subPath` | `volumeMounts[].subPath: app.conf` | **never**: a `subPath` mount is a bind mount of one file, made once at start |

How file updates work: the kubelet writes the data into a hidden timestamped directory
(`..2026_01_15_10_00_00.123456789`), points a symlink `..data` at it, and each key is a symlink
through `..data`. An update writes a new directory and swaps the `..data` link atomically. A
`subPath` mount pins the original file, so it never sees the swap. That is the **subPath
gotcha**: mounting one config file over a path in the image with `subPath` works on day one
and silently ignores every later change.

Even with a correct volume, most programs read their config once at startup. "The file
changed" is not "the app uses the new value". Rolling the pods is the reliable answer.

**Immutable** ConfigMaps and Secrets (`immutable: true`) can't be changed, only replaced
by deleting and recreating them. The kubelet stops watching them, which reduces API server load
on big clusters, and nobody can change a running app's config by accident. Pair them with a
new name per version (`app-config-v7`, or a hash suffix, below), so a config change is a
template change and rolls the Deployment.

### The downward API and projected volumes

The **downward API** gives a container facts about its own pod without calling the API:

```yaml
env:
  - name: POD_NAME
    valueFrom: { fieldRef: { fieldPath: metadata.name } }
  - name: NODE_NAME
    valueFrom: { fieldRef: { fieldPath: spec.nodeName } }
  - name: MEM_LIMIT
    valueFrom: { resourceFieldRef: { containerName: app, resource: limits.memory } }
```

Labels and annotations are available as files through a `downwardAPI` volume (and those files
update when the labels change; env vars don't).

A **projected volume** merges several sources into one directory: ConfigMaps, Secrets,
downward API files, and **service account tokens** with a chosen audience and lifetime. The
default service account token every pod gets is itself a projected volume. Projected volumes
are how you build one `/etc/app/` from several objects.

### Rolling pods when config changes

A Deployment rolls only when its **pod template** changes. A ConfigMap is a different object;
changing it changes nothing in the template. Three common ways to connect them:

1. **A checksum annotation** on the pod template, computed from the rendered config:

   ```yaml
   template:
     metadata:
       annotations:
         checksum/config: <sha256 of the ConfigMap>
   ```

   In Helm: `checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}`.
   Different config, different annotation, new ReplicaSet.
2. **A name with a content hash**: Kustomize's `configMapGenerator` names the ConfigMap
   `app-config-7g2hk9c2f8` and rewrites every reference to it, so a content change is a name
   change in the template.
3. **`kubectl rollout restart`**, which just sets a `restartedAt` annotation. Fine by hand; not
   something a pipeline should need to remember.

### Helm

**Helm** packages a set of templated manifests as a **chart**:

```
greeter/
  Chart.yaml            name, version (of the chart), appVersion (of the app)
  values.yaml           default values
  templates/            Go templates rendered with .Values, .Release, .Chart
    deployment.yaml
    configmap.yaml
    _helpers.tpl        named templates ("partials"), e.g. common labels
  charts/               dependencies (subcharts)
```

Templates are Go `text/template` plus the Sprig function library: `{{ .Values.replicaCount }}`,
`{{ .Release.Name }}`, `{{ include "greeter.labels" . | nindent 4 }}`, `{{ toYaml .Values.resources | nindent 12 }}`,
`{{ required "apiToken is required" .Values.apiToken }}`, `{{ .Values.x | b64enc }}`.

A **release** is one installation of a chart, with a name, in a namespace. Helm 3 stores each
**revision** of a release as a Secret in that namespace (`sh.helm.release.v1.<name>.v<N>`),
holding the rendered manifest and the values used. The lifecycle:

```bash
helm install greeter ./greeter -n shop --set greeting=hi      # revision 1
helm upgrade greeter ./greeter -n shop -f prod-values.yaml    # revision 2
helm history greeter -n shop
helm rollback greeter 1 -n shop                               # revision 3, same content as 1
helm uninstall greeter -n shop
```

What `helm upgrade` does: render the templates with the new values, compare with the previous
revision's manifest and the live objects (a **three-way merge**, so manual edits to fields the
chart sets are overwritten), send the changes, record the new revision. By default it does
**not wait**: it reports success once the API server accepted the objects, just like
`kubectl apply`. Flags that change that:

- `--wait` (and `--timeout`): wait until Deployments are rolled out and pods are Ready.
- `--atomic` (`--rollback-on-failure` in Helm 4): if the upgrade fails or times out, roll back
  to the previous revision. Implies `--wait`.
- `--install`: install if the release doesn't exist yet; pipelines use `helm upgrade --install`.

Values come from, lowest priority first: the chart's `values.yaml`, each `-f file` in order, then
each `--set`. `--reuse-values` keeps the last release's values and merges your new ones on top;
`--reset-values` starts again from the chart's defaults. Not knowing which one your pipeline
uses is a classic source of "my value came back".

Look before you leap:

- `helm template ./greeter --set greeting=hi` renders locally, no cluster involved.
- `helm lint ./greeter` catches template and chart errors.
- `helm get manifest greeter` and `helm get values greeter` show what the release really holds.
- `helm upgrade --dry-run=server` renders and validates against the cluster without changing it.
- The **helm-diff** plugin (`helm diff upgrade ...`) shows the change a real upgrade would make.

### Kustomize

**Kustomize** takes a different approach: no templates. You write plain YAML (a **base**) and
**overlays** that modify it, and `kustomize build` (or `kubectl kustomize`, or `kubectl apply
-k`) produces the result.

```
app/
  base/
    kustomization.yaml     resources: [deployment.yaml, service.yaml]
    deployment.yaml
    service.yaml
  overlays/
    prod/
      kustomization.yaml
      replicas-patch.yaml
```

```yaml
# overlays/prod/kustomization.yaml
resources:
  - ../../base
namespace: shop
images:
  - name: example/greeter
    newTag: "1.4.2"
patches:
  - path: replicas-patch.yaml          # a strategic merge patch: partial Deployment YAML
  - target: { kind: Deployment, name: greeter }
    patch: |-
      - op: add
        path: /spec/template/spec/containers/0/env/-
        value: { name: LOG_LEVEL, value: warn }
configMapGenerator:
  - name: greeter-config
    literals: [greeting=hello from prod]
```

The **generator** creates `greeter-config-<hash>` and rewrites references to `greeter-config` in
the Deployment, so changing the greeting changes the template and rolls the pods. Kustomize has
no release state and no rollback; it pairs well with GitOps tools (Argo CD, Flux) that supply
those.

### Which to use

- **Kustomize** when you own the YAML and need a handful of per-environment differences. It
  stays readable as plain YAML, and there's nothing to learn about templating.
- **Helm** when you distribute something to others (other teams, other companies) who need a
  documented set of knobs, when you consume third-party software (most is published as charts),
  or when you want release history and `--atomic` upgrades.
- **Both**: rendering a chart and then patching the output with Kustomize is common for
  third-party charts that lack a knob you need. Argo CD can do it directly.
- Avoid charts where every field is a value. Past a point, the chart is a worse YAML.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l08-try
kubectl config set-context --current --namespace l08-try
```

**1. Env vs volume vs subPath.**

```bash
kubectl create configmap cfg --from-literal=color=blue
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: { name: cfg-demo }
spec:
  containers:
    - name: c
      image: busybox:1.37
      command: [sh, -c, 'sleep 3600']
      env:
        - name: COLOR
          valueFrom: { configMapKeyRef: { name: cfg, key: color } }
      volumeMounts:
        - { name: v, mountPath: /cfg }
        - { name: v, mountPath: /single/color, subPath: color }
  volumes:
    - name: v
      configMap: { name: cfg }
EOF
kubectl wait --for=condition=Ready pod/cfg-demo
kubectl patch configmap cfg --type merge -p '{"data":{"color":"green"}}'
# The kubelet refreshes ConfigMap volumes on its own schedule: seconds, or a minute or two.
until kubectl exec cfg-demo -- cat /cfg/color | grep -q green; do sleep 5; done
kubectl exec cfg-demo -- sh -c 'echo env=$COLOR; echo vol=$(cat /cfg/color); echo subpath=$(cat /single/color)'
kubectl exec cfg-demo -- ls -la /cfg
```

Expect `env=blue`, `vol=green`, `subpath=blue`, and the `..data` symlink in the listing.

**2. Render a chart without a cluster.**

```bash
helm create demo
helm template rel ./demo --set replicaCount=3 | grep replicas
```

`helm create` scaffolds a full chart; read `templates/deployment.yaml` and find where each value
goes.

**3. Install, upgrade, roll back.**

```bash
helm install rel ./demo --wait
helm upgrade rel ./demo --set replicaCount=2 --wait
helm history rel
helm get values rel
helm rollback rel 1 --wait
helm history rel
kubectl get secrets -l owner=helm
```

Three revisions, and one Secret per revision.

**4. Kustomize with a generator.**

```bash
mkdir -p kz && cd kz
cat > kustomization.yaml <<'EOF'
resources: [deploy.yaml]
configMapGenerator:
  - name: app-config
    literals: [greeting=hello]
EOF
kubectl create deployment app --image=busybox:1.37 --dry-run=client -o yaml -- sleep 3600 > deploy.yaml
kubectl kustomize . | grep -E 'name: app-config'
```

The generator name has a hash suffix. Wire it into the Deployment as `envFrom` (edit
`deploy.yaml` to reference `app-config`) and run `kubectl kustomize .` again: the reference is
rewritten to the hashed name. Change the literal, render again, and the name changes.

**Clean up:**

```bash
cd .. && rm -rf kz demo
helm uninstall rel
kubectl config set-context --current --namespace default
kubectl delete namespace l08-try
```

## Common mistakes

- **`subPath` for a config file that changes.** It never updates. Mount the directory, or roll
  the pods on change.
- **Expecting env vars to change.** They are fixed when the container starts.
- **No checksum annotation in a chart.** `helm upgrade` with new config changes the ConfigMap
  and leaves the pods on the old config until something else restarts them.
- **A value that is defined but never used.** A typo in `.Values.greting` renders as an empty
  string (or the `default`), with no error. `helm template` and reading the output is the
  check; `required` makes it fail loudly.
- **Secrets in ConfigMaps**, or Secrets in `values.yaml` committed to Git. Use a Secret object,
  and get the value from a secret manager or an encrypted source.
- **`helm upgrade` without `--wait`** in a pipeline. The job goes green while the pods crash.
- **Editing live objects that a chart owns.** The next upgrade overwrites the edit.
- **`--reuse-values` surprises.** A default you changed in the chart's `values.yaml` never
  arrives, because the release keeps the old merged values.

## Practice more

- [drills/b2-k8s-crashloop](../drills/b2-k8s-crashloop/): a crash loop after a config change,
  with no logs to go on.

## AWS ↔ GCP

| Need | AWS | GCP |
|---|---|---|
| External secret store | Secrets Manager, SSM Parameter Store | Secret Manager |
| Sync into Kubernetes Secrets | External Secrets Operator, or the AWS Secrets Store CSI provider | External Secrets Operator, or the Secret Manager add-on (CSI) for GKE |
| Pod identity to read them | EKS Pod Identity or IRSA | Workload Identity Federation for GKE |
| Chart registry | Helm charts as OCI artifacts in ECR | Helm charts as OCI artifacts in Artifact Registry |
| Encrypt Secrets in etcd with your key | EKS envelope encryption with KMS | GKE application-layer secrets encryption with Cloud KMS |

## Check yourself

1. A ConfigMap is mounted with `subPath`. You change it. When does the app see the change?
2. Why does `helm upgrade --set greeting=hi` often leave the pods serving the old greeting,
   and what's the standard fix in a chart?
3. What makes a Secret different from a ConfigMap, given that both are just base64 or plain
   text in the API?
4. What does Kustomize's `configMapGenerator` do that a plain ConfigMap doesn't?
5. Your pipeline runs `helm upgrade` and goes green, but the new pods are crash-looping. What
   flags would have caught it, and what would `--atomic` have done?
6. Where does Helm 3 keep a release's history?

<details>
<summary>Answers</summary>

1. Never, for that container. A `subPath` mount is fixed at container start. A new pod sees
   the new value.
2. The upgrade changes the ConfigMap but not the pod template, so the Deployment doesn't roll,
   and the app read its config at startup (or the file is a `subPath` mount). Add a
   `checksum/config` annotation to the pod template computed from the rendered ConfigMap.
3. Handling: tighter RBAC by convention, tmpfs on the node, optional encryption at rest in
   etcd, special treatment by audit and policy tools. The encoding is not protection.
4. It adds a hash of the content to the name and rewrites every reference, so a content change
   becomes a pod template change and rolls the workload. Old versions stay until pruned.
5. `--wait` (with a `--timeout`) makes the command wait for the rollout and fail if it doesn't
   finish. `--atomic` also rolls the release back to the previous revision on failure.
6. In Secrets in the release's namespace, one per revision, named
   `sh.helm.release.v1.<release>.v<revision>`.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a small chart where new values don't take effect,
config changes don't roll the pods, and a token ended up in a ConfigMap. Fix the chart.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 15 "Installing applications" (apps as sets of objects,
  templating and overlays, deploying as a unit), and ch. 8 (how Secrets and ConfigMaps reach
  the pod).
- ConfigMaps: <https://kubernetes.io/docs/concepts/configuration/configmap/>
- Secrets: <https://kubernetes.io/docs/concepts/configuration/secret/>
- Good practices for Secrets: <https://kubernetes.io/docs/concepts/security/secrets-good-practices/>
- Downward API: <https://kubernetes.io/docs/concepts/workloads/pods/downward-api/>
- Projected volumes: <https://kubernetes.io/docs/concepts/storage/projected-volumes/>
- Kustomize: <https://kubernetes.io/docs/tasks/manage-kubernetes-objects/kustomization/>
- Helm documentation (charts, templates, `helm upgrade`): <https://helm.sh/docs/>
- Helm chart tips, including the checksum annotation:
  <https://helm.sh/docs/howto/charts_tips_and_tricks/>
