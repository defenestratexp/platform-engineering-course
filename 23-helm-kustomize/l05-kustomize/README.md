# l05 Kustomize in depth: bases, overlays, components, patches and generators

By the end you can lay out a base with overlays and components, predict what each
transformer does to the output, choose between a strategic merge patch and a JSON patch and
know how each fails, use generators and hash suffixes so config changes roll pods, and render
a third-party Helm chart through Kustomize to patch what the chart doesn't expose.

## Why it matters on a platform team

Kustomize is built into `kubectl`, Argo CD, Flux and Config Sync, and it's how many platform
repositories express "the same thing, slightly different, in twelve places": per environment,
per region, per cluster. Its appeal is that everything stays plain Kubernetes YAML. Its risk is
that a patch that matches nothing, an image rule that names the image slightly differently, or
a component in the wrong overlay renders perfectly valid YAML for the wrong environment, and
the first sign is production running the dev image.

## Concepts

[05 l08](../../05-kubernetes-core/l08-config-packaging/) showed a base and an overlay. This
lesson is how Kustomize actually builds the output.

### The build, in order

A `kustomization.yaml` names inputs and transformations. `kubectl kustomize [dir]` (or
`kustomize build`) does, roughly:

```
1. load resources:   files, other kustomizations (recursively), remote bases
2. run generators:   configMapGenerator, secretGenerator, helmCharts
3. add components:   each component's resources, generators and patches
4. apply patches:    strategic merge and JSON 6902, in listed order
5. run transformers: namespace, namePrefix/Suffix, labels, annotations, images, replicas
6. fix references:   rename every reference to a renamed object (hash suffixes, prefixes)
7. print the result
```

An overlay's `resources: [../../base]` runs that whole pipeline for the base first and then
treats its output as input. Overlays can't reach inside a base; they only see what it renders.
That's the property that makes Kustomize predictable. It also means an overlay's patches see
the names the base produced, before the overlay's own `namePrefix` runs. A strategic merge
patch aimed at a name that doesn't exist fails the build (`no resource matches strategic
merge patch`); a patch with a `target:` selector that matches nothing is silently skipped.

`kubectl` embeds a specific Kustomize version (`kubectl version --client` prints it), and
Argo CD and Config Sync embed their own. Pin and check the version your GitOps tool uses; the
standalone `kustomize` CLI can be newer than all of them.

### Transformers: the one-liners

| Field | Effect | Watch out for |
|---|---|---|
| `namespace: shop` | sets `metadata.namespace` on every namespaced object, and fixes namespaces in references like RoleBinding subjects | cluster-scoped objects are left alone |
| `namePrefix`, `nameSuffix` | renames every object and every reference to it | references Kustomize doesn't know about (a URL in a ConfigMap) aren't renamed |
| `labels` (with `includeSelectors`) | adds labels to metadata, and with `includeSelectors: true` also to selectors and pod templates | changing selector labels on an existing Deployment fails: selectors are immutable |
| `commonLabels` | the old form of `labels` with `includeSelectors: true` | deprecated in Kustomize v5; avoid |
| `commonAnnotations` | adds annotations everywhere | |
| `images` | rewrites `image:` fields by image **name** | the name must match as written in the manifests |
| `replicas` | sets `spec.replicas` by object name | fights an HPA if both own replicas |

The `images` transformer matches the image name exactly as written, without registry
normalisation. `busybox:1.37` in the base is matched by `name: busybox`; an entry for
`docker.io/library/busybox` matches nothing, raises no error, and leaves the base's tag in
place. Check the rendered image, not the kustomization, in CI.

```yaml
images:
  - name: busybox                 # as written in the manifests
    newName: mirror.example.com/library/busybox
    newTag: "1.36.1"
  - name: api
    digest: sha256:4c1b...        # pin by digest
```

### Strategic merge patches

A strategic merge patch is a partial object. Kustomize finds the target by kind and name and
merges it in, using the **merge rules from the Kubernetes API schema**:

- maps merge key by key;
- lists of objects with a **merge key** merge item by item: `containers` and
  `initContainers` by `name`, `env` by `name`, `ports` by `containerPort`, `volumes` by
  `name`;
- other lists are replaced whole.

```yaml
# overlays/prod/sizing.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
spec:
  template:
    spec:
      containers:
        - name: api               # the merge key: must match the base's container name
          resources:
            limits: { cpu: 500m, memory: 128Mi }
          env:
            - name: LOG_LEVEL     # merged into the existing env list by name
              value: warn
```

The dangerous case is a merge key that doesn't match: `name: app` when the container is
called `api` doesn't fail. It **adds a second container** called `app`, with no image. The
build succeeds; the API server rejects the Deployment (`spec.template.spec.containers[0].image:
Required value`), or worse, the build output feeds another patch that now indexes the wrong
container.

Directives give you control where merging isn't what you want: `$patch: delete` (remove a list
item or map), `$patch: replace` (replace instead of merge), and `$retainKeys`. Custom resources
have no merge metadata, so their lists are replaced whole.

### JSON 6902 patches

A JSON patch is a list of operations on paths:

```yaml
patches:
  - target: { kind: Deployment, name: api }
    patch: |-
      - op: replace
        path: /spec/template/spec/containers/0/env/1/value
        value: warn
      - op: add
        path: /spec/template/spec/tolerations
        value: [{ key: dedicated, operator: Equal, value: batch, effect: NoSchedule }]
```

Operations: `add`, `remove`, `replace`, `move`, `copy`, `test`. Paths use list **indexes**
(`/-` appends). That makes JSON patches precise and fragile: reorder the base's env list, or
let an earlier patch insert a container, and `env/1` now points at something else. `replace`
fails loudly if the path doesn't exist (`doc is missing path`); a wrong index that does exist
changes the wrong field silently.

Rule of thumb: strategic merge for anything with merge keys (containers, env, volumes, ports);
JSON patch for removing fields, for lists without merge keys, for custom resources, and
for operations on many objects at once (`target` takes `kind`, `name` as a regex,
`labelSelector`, `annotationSelector`). Both kinds go under `patches:`; the old
`patchesStrategicMerge` and `patchesJson6902` fields are deprecated.

### Components: optional features

A **component** (`kind: Component`) is a reusable bundle of resources, generators and patches
that an overlay opts into:

```yaml
# components/hpa/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1alpha1
kind: Component
resources:
  - hpa.yaml
```

```yaml
# overlays/prod/kustomization.yaml
resources:
  - ../../base
components:
  - ../../components/hpa
```

Components are applied after the overlay's own resources and can patch them, which a base
can't. They also compose: an overlay can list several. Building the same thing from two
bases that both include a common base fails instead (`may not add resource with an already
registered id`). Use components for features that
vary independently of environment: autoscaling, a monitoring sidecar, a debug toolbox,
regional settings. A component listed under `resources:` instead of `components:` is an
error, not a no-op, which helps.

### Generators and hash suffixes

`configMapGenerator` and `secretGenerator` build ConfigMaps and Secrets from literals, files
or env files, and append a hash of the content to the name:

```yaml
configMapGenerator:
  - name: api-site
    files:
      - index.html
```

renders `api-site-5m8t2c7k9b`, and step 6 of the build rewrites every reference to
`api-site` (volumes, `envFrom`, `configMapKeyRef`) to the hashed name. Change the content and
the name changes, so the Deployment's pod template changes and the pods roll. That's
Kustomize's answer to the stale-config problem Helm solves with checksum annotations.

- An overlay modifies a base's generator with `behavior: merge` (add or override keys) or
  `replace`. `create` (the default) fails if the base already generates that name.
- `generatorOptions.disableNameSuffixHash: true` turns hashing off. It's occasionally needed
  (something outside Kustomize refers to the name), but then config changes no longer roll
  pods. References inside the build are rewritten either way, so "the Deployment needs a
  fixed name" is almost never the real reason.
- Old hashed ConfigMaps are left behind by `kubectl apply`. They're garbage to clean up
  (`kubectl apply --prune` with an ApplySet, or a GitOps tool that prunes), and also what
  makes a rollback to the previous ReplicaSet work.
- `secretGenerator` puts plain-text secrets in Git. Use it only for non-secret test data or
  with a decryption step (SOPS) you trust.

### Replacements: copying a field from one object into another

`replacements` copy a value from a source field into target fields, for example the Service's
name into a ConfigMap URL. It replaces the deprecated `vars`. Use it sparingly: every
replacement is an implicit dependency between objects that a reader has to discover.

### Kustomize and Helm together

Two ways to patch a third-party chart without forking it:

- **Kustomize inflates the chart.** `helmCharts:` in a kustomization runs `helm template` and
  feeds the output into the build, where your patches apply. It needs `--enable-helm` and a
  `helm` binary:

  ```yaml
  helmCharts:
    - name: ingress-nginx
      repo: https://kubernetes.github.io/ingress-nginx
      version: 4.11.3
      releaseName: edge
      namespace: edge
      valuesFile: values-prod.yaml
      skipTests: true          # helm template includes test pods otherwise
  ```

  This is `helm template`, not `helm install`: no release record, no `lookup`, hooks rendered
  as plain objects. Argo CD and Config Sync can both build kustomizations with `helmCharts`
  when configured to.
- **Helm runs Kustomize as a post-renderer.** `helm install --post-renderer [executable]`
  (Helm 3) pipes the rendered manifests through your program, typically a script that runs
  `kustomize build`, and installs the result as a normal release with history and rollback.
  In Helm 4 the post-renderer must be a **plugin**, not an arbitrary executable.

Both are for the field the chart doesn't expose: a toleration, an annotation, a security
context. If you patch half the chart, you've forked it, just less visibly.

### Applying: `kubectl apply -k`, and what it doesn't do

`kubectl apply -k [dir]` builds and applies. It creates and updates, but never deletes an object
you removed from the kustomization; that needs `--prune` (with an ApplySet) or a GitOps tool.
Kustomize also keeps no history and has no rollback: Git is the history, and rollback is a
revert and a re-apply.

## Try it

`kubectl` alone; a cluster only for the last step.

```bash
cd "$(mktemp -d)" && mkdir -p base overlays/prod components/debug
cat > base/deployment.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
spec:
  replicas: 1
  selector:
    matchLabels: { app: api }
  template:
    metadata:
      labels: { app: api }
    spec:
      containers:
        - name: api
          image: busybox:1.37
          command: ["sleep", "3600"]
          env:
            - { name: APP_MODE, value: standard }
            - { name: LOG_LEVEL, value: info }
          volumeMounts:
            - { name: config, mountPath: /config }
      volumes:
        - name: config
          configMap: { name: api-config }
EOF
cat > base/kustomization.yaml <<'EOF'
resources: [deployment.yaml]
configMapGenerator:
  - name: api-config
    literals: [greeting=hello]
EOF
cat > overlays/prod/kustomization.yaml <<'EOF'
namespace: l05-try
resources: [../../base]
images:
  - name: docker.io/library/busybox
    newTag: "1.36.1"
patches:
  - path: sizing.yaml
EOF
cat > overlays/prod/sizing.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
spec:
  template:
    spec:
      containers:
        - name: app
          resources:
            limits: { cpu: 500m, memory: 128Mi }
EOF
kubectl kustomize overlays/prod
```

**1. Read the output.** The image is still `busybox:1.37` (the `images` entry matched
nothing), and the pod has two containers, the second called `app` with only `resources`. Both
builds "succeeded".

**2. Fix both.** Change the image name to `busybox` and the container name to `api`, and
build again. One container, `busybox:1.36.1`, with limits.

**3. Generators.** Note the ConfigMap is `api-config-[hash]` and the volume refers to the same
name. Change `greeting=hello` to `greeting=hi` in the base and build again: new hash, new
volume reference, so a new pod template.

```bash
kubectl kustomize overlays/prod | grep -E 'api-config'
```

**4. A JSON patch with an index.** Add to the prod kustomization's `patches:`:

```yaml
  - target: { kind: Deployment, name: api }
    patch: |-
      - op: replace
        path: /spec/template/spec/containers/0/env/0/value
        value: warn
```

Build: `APP_MODE` is now `warn`, not `LOG_LEVEL`. Change the index to `1`, or better, move the
change into `sizing.yaml` as an env entry with `name: LOG_LEVEL`.

**5. A component.**

```bash
cat > components/debug/kustomization.yaml <<'EOF'
apiVersion: kustomize.config.k8s.io/v1alpha1
kind: Component
patches:
  - target: { kind: Deployment }
    patch: |-
      - op: add
        path: /metadata/annotations
        value: { debug.example.com/enabled: "true" }
EOF
printf 'components:\n  - ../../components/debug\n' >> overlays/prod/kustomization.yaml
kubectl kustomize overlays/prod | grep debug.example.com
```

**6. Inflate a Helm chart and patch it.**

```bash
mkdir -p vendor/charts && helm create vendor/charts/demo >/dev/null
cat > vendor/kustomization.yaml <<'EOF'
helmGlobals:
  chartHome: charts
helmCharts:
  - name: demo
    releaseName: shop
    namespace: shop
    skipTests: true
    valuesInline:
      replicaCount: 2
patches:
  - target: { kind: Deployment }
    patch: |-
      - op: add
        path: /spec/template/spec/tolerations
        value: [{ key: dedicated, operator: Equal, value: shop, effect: NoSchedule }]
EOF
kubectl kustomize vendor 2>&1 | head -3
kubectl kustomize --enable-helm vendor | grep -E '^kind|replicas|dedicated'
```

Without `--enable-helm` it refuses; with it, the chart renders and the toleration the chart
doesn't offer is patched in.

**7. Apply to the cluster.**

```bash
kubectl --context k3d-practice create namespace l05-try
kubectl --context k3d-practice apply -k overlays/prod
kubectl --context k3d-practice -n l05-try get deploy,cm
```

**Clean up:**

```bash
kubectl --context k3d-practice delete namespace l05-try
```

## Common mistakes

- **An `images` entry that doesn't match the name as written.** No error; the base's tag ships.
- **A strategic merge patch with the wrong container name.** A second, image-less container.
- **JSON patches with list indexes into lists someone else owns.** Right today, wrong after
  the base reorders.
- **`disableNameSuffixHash` "because the Deployment needs a fixed name".** References are
  rewritten anyway; you've just stopped config changes from rolling pods.
- **`commonLabels` (or `labels` with `includeSelectors`) added to a live app.** Changes
  selectors: `field is immutable` on apply.
- **A feature in the wrong overlay.** Components make "which environments get X" a list you can
  read; copy-pasted patches don't.
- **Expecting `kubectl apply -k` to delete removed objects.** It doesn't without `--prune`.
- **Different Kustomize versions in CI, `kubectl` and the GitOps tool.** The same tree renders
  differently. Pin and check.
- **`helmCharts` without `skipTests`.** The chart's test pods get applied as normal objects.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| GitOps that builds kustomizations | Config Sync (renders Kustomize and Helm, through its hydration controller), or Argo CD | Argo CD or Flux |
| Per-cluster and per-region variation | overlays per fleet cluster, or Config Sync `ClusterSelector`s; fleet-wide packages | overlays per cluster, or Argo CD ApplicationSet generators |
| Registry rewrites with `images` | `[region]-docker.pkg.dev/[project]/[repo]/[image]` | `[account].dkr.ecr.[region].amazonaws.com/[image]` |

## Check yourself

1. A base produces Deployment `web`. The overlay sets `namePrefix: prod-` and has a patch that
   targets `name: prod-web`. What happens, and why?
2. An overlay's `images` entry says `name: registry.example.com/acme/api` and the base says
   `image: api:1.0`. What does the output use?
3. When is a JSON 6902 patch the better choice than a strategic merge patch?
4. Why does a `configMapGenerator` make config changes roll pods, and what does
   `disableNameSuffixHash` change?
5. What is the difference between a base and a component?
6. You need one toleration on a third-party chart's Deployment. Name two ways to add it
   without forking the chart, and what each gives up.

<details>
<summary>Answers</summary>

1. Nothing: a `target` selector that matches no object is skipped without an error, and
   patches run before the overlay's `namePrefix` renames `web`. (A strategic merge patch file
   naming `prod-web` would fail the build instead.) Target `name: web`.
2. `api:1.0`: the entry matches by name as written, and `registry.example.com/acme/api` isn't `api`.
3. Removing fields, lists without merge keys, custom resources (no merge metadata), and
   precise operations on many objects selected by `target`.
4. The name carries a hash of the content and every reference is rewritten to it, so new
   content means a new pod template. With hashing disabled the name stays the same, the pod
   template doesn't change, and pods keep the old content until restarted.
5. A base is a complete set of resources an overlay builds on. A component is an optional,
   reusable bundle of resources and patches that an overlay opts into, applied after the
   overlay's resources so it can patch them.
6. `helmCharts` in a kustomization (`--enable-helm`), which renders with `helm template` and
   gives up Helm's release history, rollback, `lookup` and hooks-as-hooks; or a Helm
   post-renderer that runs Kustomize, which keeps the Helm release but adds a moving part
   (and in Helm 4 must be a plugin).

</details>

## The challenge

[challenge/README.md](challenge/README.md): a base, a component and three overlays after a
"hardening" PR: prod doesn't build, would ship the dev image, has the wrong log level, and the
wrong environment autoscales; nowhere do config changes roll pods.

## Further reading

- _Cloud Native DevOps with Kubernetes_, 2nd ed. (Domingus & Arundel), ch. 12 "Deploying
  Kubernetes Applications" (Kustomize alongside Helm and other tools).
- _Production Kubernetes_ (Rosso, Lander, Brand & Harris), ch. 16 "Platform Abstractions"
  (Helm rendering plus Kustomize patching as a middle ground).
- Kubernetes docs: [Declarative management with Kustomize](https://kubernetes.io/docs/tasks/manage-kubernetes-objects/kustomization/).
- Kustomize reference: <https://kubectl.docs.kubernetes.io/references/kustomize/>, including
  [patches](https://kubectl.docs.kubernetes.io/references/kustomize/kustomization/patches/),
  [components](https://kubectl.docs.kubernetes.io/guides/config_management/components/) and
  [helmCharts](https://kubectl.docs.kubernetes.io/references/kustomize/builtins/#_helmchartinflationgenerator_).
- Strategic merge patch keys: <https://kubernetes.io/docs/tasks/manage-kubernetes-objects/update-api-object-kubectl-patch/>
