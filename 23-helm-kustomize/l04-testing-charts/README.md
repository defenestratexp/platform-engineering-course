# l04 Testing charts: lint, schema checks, unit tests, chart tests and hooks

By the end you can build a CI gate for a chart in layers (lint, render plus schema
validation against a target Kubernetes version, unit tests, golden files), say which faults
each layer catches and misses, write a `helm test` that can actually fail, and use hooks
knowing how they fail and what they leave behind.

## Why it matters on a platform team

A chart change is a change to every service that uses it, and most chart bugs don't break the
render: they produce valid YAML that does the wrong thing. A pipeline that only runs
`helm lint` will happily ship a PodDisruptionBudget that stopped rendering or an API version
the next cluster upgrade removes. Platform teams own the shared charts and the upgrade
calendar, so they need a gate that catches those before merge, in seconds, without a cluster.

## Concepts

### What can be wrong with a chart, and what finds it

| Fault | Example | Found by |
|---|---|---|
| template doesn't parse | `{{ .Values.port }` | `helm lint`, `helm template` |
| rendered text isn't YAML | wrong `indent` | `helm lint`, `helm template` |
| values have the wrong type or are missing | `replicaCount: three` | `values.schema.json`, checked by lint and template |
| objects break the Kubernetes schema | `containerPort: "8080"`, a misspelled field | kubeconform (offline), or a server-side dry run |
| API version removed in the target cluster | `policy/v1beta1` PDB on 1.25+ | kubeconform with `-kubernetes-version`, `pluto`, a dry run against that version |
| chart renders valid YAML that does the wrong thing | the PDB disappears at 2 replicas; TLS block lost | unit tests, golden files |
| violates your policy | no limits, `:latest`, root containers | policy tests (Conftest, Kyverno CLI, the same CEL as admission) |
| works on paper, broken in a cluster | Service selects nothing; app can't reach its database | install in a test cluster, `helm test`, smoke tests |

Each layer is cheap to add, and none of them covers the next one's faults.

### Layer 1: `helm lint`

`helm lint [chart] [-f values.yaml]` loads the chart, checks `Chart.yaml`, validates values
against the schema, renders every template, and checks the output parses as YAML and that
names look valid. It reports `[INFO]`, `[WARNING]` and `[ERROR]`. Without `--strict` warnings
don't fail the command, so in CI always use `--strict`. Lint renders with the values you give
it; a template behind `ingress.enabled` is only linted if some run enables it.

### Layer 2: render, then validate against Kubernetes

`helm template` doesn't validate objects against the Kubernetes API. A misspelled field,
a string where an integer belongs, or an API version that no longer exists all render
cleanly. Pipe the output into a schema validator:

```bash
helm template ci ./chart -f ci/prod-values.yaml \
  | kubeconform -strict -summary -kubernetes-version 1.35.0
```

- **kubeconform** validates against JSON schemas generated from the Kubernetes OpenAPI spec
  for the version you name. `-strict` rejects unknown fields and duplicate keys. An object
  whose kind or API version doesn't exist in that version fails with `could not find schema`,
  which is how removed APIs are caught.
- It downloads schemas at run time (cache them with `-cache [dir]`, or vendor them for
  offline CI). **CRDs** need their own schemas: add `-schema-location default -schema-location
  [path or URL template]` pointing at schemas generated from your CRDs (community catalogues
  exist for common ones). `-ignore-missing-schemas` makes CRDs pass, and also makes removed
  APIs pass, so use it only together with a separate deprecation check.
- The other option is `kubectl apply --dry-run=server -f -` against a real cluster of the
  target version. It's exact, it runs admission (including your policies), and it needs
  a cluster and credentials in CI.

Render more than the defaults. Charts are mostly conditionals; a gate that renders only
`values.yaml` never sees the Ingress, the HPA or the TLS block. Keep a small set of values
files that switch everything on (Chart Testing's convention is `ci/*-values.yaml`) and render
each.

### Layer 3: unit tests with helm-unittest

The helm-unittest plugin renders templates with given values and asserts on the result, no
cluster involved. Tests are YAML files in the chart's `tests/` directory:

```yaml
# tests/pdb_test.yaml
suite: pod disruption budget
templates:
  - templates/pdb.yaml
tests:
  - it: exists when there is more than one replica
    set:
      replicaCount: 3
    asserts:
      - isKind:
          of: PodDisruptionBudget
      - equal:
          path: spec.minAvailable
          value: 1
  - it: is absent for a single replica
    set:
      replicaCount: 1
    asserts:
      - hasDocuments:
          count: 0
```

Run with `helm unittest ./chart`. Useful assertions: `equal`, `notEqual`, `exists`/`notExists`,
`contains` (an item in a list), `matchRegex`, `isKind`, `hasDocuments`, `isNullOrEmpty`,
`failedTemplate` (assert that bad input fails with a message). Add `tests/` to `.helmignore`
so tests aren't packaged.

Write tests for **behaviour your users rely on**, not for every line: "a PDB exists whenever
there's more than one replica", "TLS uses the configured secret", "pods never run as root",
"bad input fails with a clear message". Each test pins a promise in the values interface.

### Layer 3, alternative: golden files

Render a few values sets, commit the output as golden files, and fail CI when the render
differs:

```bash
for f in ci/*-values.yaml; do
  helm template golden ./chart -f "$f" > "golden/$(basename "$f" -values.yaml).yaml"
done
git diff --exit-code golden/
```

Golden files catch **every** change, intended or not, and make reviews concrete: the PR shows
exactly how the rendered output moves. The cost is noise: any template change touches the
goldens, and reviewers learn to regenerate without reading. Pin everything that varies
(`helm template` is deterministic, but chart versions in labels change on every bump), and
keep the number of value sets small. helm-unittest's `matchSnapshot` assertion is the same idea
inside the test framework. Many teams use both: unit tests for promises, a golden diff
posted on the PR for review.

### Layer 4: chart tests with `helm test`

A chart test is a Pod (or Job) in the chart, usually under `templates/tests/`, annotated
`helm.sh/hook: test`. `helm install` doesn't create it; `helm test [release]` does, waits for
it, and fails if it fails. It runs against the live release, so it can check what rendering
can't: the Service routes to Ready pods, the app answers, a dependency is reachable.

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: {{ include "app.fullname" . }}-smoke
  annotations:
    helm.sh/hook: test
    helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded
spec:
  restartPolicy: Never
  containers:
    - name: smoke
      image: busybox:1.36.1
      command: ["wget", "-q", "-T", "5", "-O", "/dev/null",
                "http://{{ include "app.fullname" . }}:{{ .Values.service.port }}/healthz"]
```

A chart test is only useful if it **can fail**. The scaffold's test is a `wget` to the
Service; it's common to see it wrapped in `sh -c "... ; echo done"` or `|| true`, which makes
the container exit 0 whatever happens. Check that a test fails by breaking what it tests.
`helm test` also runs the tests of every subchart, third-party ones included; `--filter
name=...` selects.

`ct install` from the Chart Testing tool automates the loop for CI: create a namespace,
install the chart once per `ci/*-values.yaml`, run `helm test`, uninstall. With a kind or k3d
cluster in CI it runs in a few minutes.

### Hooks: how they work and how they fail

Any templated object becomes a hook with the `helm.sh/hook` annotation:

| Hook | Runs |
|---|---|
| `pre-install`, `post-install` | before any release object is created / after all are created (and ready, with `--wait`) |
| `pre-upgrade`, `post-upgrade` | the same around an upgrade |
| `pre-rollback`, `post-rollback` | around a rollback |
| `pre-delete`, `post-delete` | around an uninstall |
| `test` | only on `helm test` |

Helm creates hooks of one event in order of `helm.sh/hook-weight` (a **string**, `"-5"`,
ascending; same weight: by kind, then name), and for Jobs and Pods waits until each completes
before moving on. Typical uses: a database migration Job as `pre-upgrade`, a cache warm-up as
`post-install`.

Hooks are not part of the release's manifest. That has consequences:

- **Helm doesn't delete them on uninstall**, and doesn't update them on upgrade. What removes
  a hook object is its `helm.sh/hook-delete-policy`:
  `before-hook-creation` (delete the previous one before creating the new one: the default when
  you set none), `hook-succeeded`, `hook-failed`. `before-hook-creation,hook-succeeded` is the
  usual choice: re-runs work, successful runs leave nothing, failures leave their pod and logs.
- **A failing pre-upgrade hook fails the upgrade before any release object changes.** Good for
  migrations: a failed migration stops the rollout. But a hook that hangs blocks the upgrade
  until `--timeout`, and `--atomic` then rolls back the release, **not** what the hook did to
  your database. Migrations must be safe to re-run and backward compatible with the old
  version of the app.
- **A hook can't depend on release objects that don't exist yet.** A `pre-install` Job that
  mounts the chart's ConfigMap fails, because the ConfigMap is created after pre-install hooks.
  Make that ConfigMap a hook too, with a lower weight.
- `--no-hooks` skips them all, including the migration you needed.
- GitOps tools translate hooks. Argo CD maps Helm hooks onto its own sync phases (pre-install
  and pre-upgrade both become PreSync, so they run on **every** sync), and doesn't run `test`
  hooks; [l06](../l06-choosing-and-operating/) covers it.

## Try it

From this lesson's directory, so the challenge's `tools.sh` can provide kubeconform and
helm-unittest (pinned downloads into the challenge's `.cache/` if you don't have them):

```bash
L04=$PWD
. "$L04/challenge/tools.sh" && need_kubeconform && need_helm_unittest
cd "$(mktemp -d)"
helm create web >/dev/null
```

**1. Lint, strictly.**

```bash
helm lint --strict web
```

**2. Render and validate, and catch a type error lint misses.**

```bash
helm template ci web | "$KUBECONFORM" -strict -summary -kubernetes-version 1.35.0
sed -i 's/containerPort: {{ .Values.service.port }}/containerPort: "{{ .Values.service.port }}"/' web/templates/deployment.yaml
helm lint --strict web | tail -1
helm template ci web | "$KUBECONFORM" -strict -summary -kubernetes-version 1.35.0
sed -i 's/containerPort: "{{ .Values.service.port }}"/containerPort: {{ .Values.service.port }}/' web/templates/deployment.yaml
```

Lint passes; kubeconform reports the Deployment invalid.

**3. A removed API version.**

```bash
cat > web/templates/pdb.yaml <<'EOF'
apiVersion: policy/v1beta1
kind: PodDisruptionBudget
metadata:
  name: {{ include "web.fullname" . }}
spec:
  minAvailable: 1
  selector:
    matchLabels:
      {{- include "web.selectorLabels" . | nindent 6 }}
EOF
helm template ci web | "$KUBECONFORM" -strict -summary -kubernetes-version 1.35.0
helm template ci web | "$KUBECONFORM" -strict -summary -kubernetes-version 1.24.0
sed -i 's#policy/v1beta1#policy/v1#' web/templates/pdb.yaml
```

Invalid against 1.35, valid against 1.24: the version you validate against matters.

**4. A unit test.**

```bash
mkdir -p web/tests
cat > web/tests/pdb_test.yaml <<'EOF'
suite: pdb
templates:
  - templates/pdb.yaml
tests:
  - it: keeps one pod available
    asserts:
      - equal:
          path: spec.minAvailable
          value: 1
EOF
helm unittest web
sed -i 's/minAvailable: 1/minAvailable: 0/' web/templates/pdb.yaml
helm unittest web | tail -5
sed -i 's/minAvailable: 0/minAvailable: 1/' web/templates/pdb.yaml
```

**5. A golden file.**

```bash
mkdir -p golden
helm template golden web > golden/default.yaml
sed -i 's/^replicaCount: 1/replicaCount: 2/' web/values.yaml
helm template golden web | diff -u golden/default.yaml - ; echo "diff exit: $?"
sed -i 's/^replicaCount: 2/replicaCount: 1/' web/values.yaml
```

The diff shows exactly what a one-line values change does to the output, and exits 1: in CI
that fails the build until someone regenerates the golden file and a reviewer reads the diff.

**6. A chart test that can fail.** The scaffold includes `templates/tests/test-connection.yaml`.

```bash
kubectl create namespace l04-try
helm install web ./web -n l04-try --wait --kube-context k3d-practice
helm test web -n l04-try --kube-context k3d-practice
kubectl -n l04-try patch service web --type merge \
  -p '{"spec":{"ports":[{"name":"http","port":80,"targetPort":9999}]}}'
helm test web -n l04-try --kube-context k3d-practice
kubectl -n l04-try get pods
```

The patched Service sends traffic to a port nothing listens on, so the second run fails. The
scaffold's test sets no delete policy, so the default `before-hook-creation` removed the
first run's pod when the second started, and the failed pod stays in `Error` with its logs
(`kubectl -n l04-try logs web-test-connection`).

**Clean up:**

```bash
helm uninstall web -n l04-try --kube-context k3d-practice
kubectl delete namespace l04-try
```

## Common mistakes

- **`helm lint` without `--strict`, on the defaults only.** Warnings pass and conditional
  templates are never rendered.
- **No schema validation of rendered output.** Wrong types and removed APIs reach the cluster.
- **`-ignore-missing-schemas` to make CRDs pass.** Removed built-in APIs now pass too.
- **Validating against the wrong Kubernetes version.** Validate against the version you're
  upgrading **to**, before the upgrade.
- **Chart tests that can't fail.** `; echo`, `|| true`, or a test against something that
  always answers. Break the thing and watch it fail once.
- **Golden files regenerated without reading the diff.** Then they test nothing.
- **Hooks without a delete policy.** Succeeded Jobs and Pods pile up; a hook with a fixed name
  and `hook-succeeded` only fails on re-run after a failure (`already exists`).
- **Non-idempotent migration hooks.** Re-running after a timeout corrupts data; `--atomic`
  won't undo it.
- **Hook weights as numbers.** `helm.sh/hook-weight: 5` is an integer and annotations must be
  strings: `"5"`.

## AWS ↔ GCP

Chart testing is cloud-neutral and should mostly run **without** a cloud cluster. Where the
cloud matters:

| Need | GCP | AWS |
|---|---|---|
| CI runner | Cloud Build, or GitHub Actions with Workload Identity Federation | CodeBuild, or GitHub Actions with an OIDC role |
| Test cluster for `ct install` | kind/k3d in the runner; GKE only when you test cloud integrations (load balancers, Workload Identity) | kind/k3d; EKS for IRSA, load balancer controller tests |
| Schemas for cloud CRDs | Config Connector, GKE `BackendConfig`, `ComputeClass`: generate kubeconform schemas from the CRDs | AWS Load Balancer Controller, Karpenter CRDs: same approach |
| Deprecation check before an upgrade | GKE deprecation insights in the console, plus kubeconform/pluto in CI | EKS upgrade insights, plus the same CI checks |

## Check yourself

1. Name a chart bug that passes `helm lint --strict` and fails kubeconform, and one that passes
   both.
2. Why does a CI gate need several values files, and where do they usually live?
3. What does `-ignore-missing-schemas` hide besides CRDs?
4. A chart test is `sh -c "wget -q http://web/ ; echo ok"`. Why does it never fail?
5. A `pre-upgrade` migration Job times out and the pipeline used `--atomic`. What state are the
   release and the database in?
6. Golden files or unit tests for a shared platform chart: what does each catch that the
   other doesn't?

<details>
<summary>Answers</summary>

1. `containerPort: "8080"` (a string) or a `policy/v1beta1` PDB passes lint and fails
   kubeconform at 1.35. A PDB that stops rendering at the default replica count passes both;
   only a behavioural test catches it.
2. Charts are mostly conditionals. Each values file switches on different templates
   (Ingress, TLS, HPA). By convention in `ci/*-values.yaml`, excluded from packaging.
3. Built-in objects whose API version doesn't exist in the target Kubernetes version: the
   schema is missing for the same reason.
4. The shell's exit code is the last command's, `echo`, which always succeeds.
5. The release is rolled back to the previous revision (if the rollback itself succeeded).
   The database keeps whatever the half-run migration did. Rollback only applies manifests.
6. Unit tests pin specific promises and stay quiet about unrelated changes. Golden files
   catch every change to the rendered output, including ones nobody thought to test, at the
   cost of noise on every template change.

</details>

## The challenge

[challenge/README.md](challenge/README.md): build `ci.sh` for a chart, graded by six broken
copies it must stop and one good copy it must pass, and write a `helm test` that fails when
the Service doesn't reach the app.

## Further reading

- _Learning Helm_ (Butcher, Farina & Dolitsky), ch. 4 (`helm lint`), ch. 5 (debugging
  templates) and ch. 6 "Advanced Chart Features" (hooks, `helm test`, Chart Testing).
- _Cloud Native DevOps with Kubernetes_, 2nd ed. (Domingus & Arundel), ch. 12 (validating
  manifests in CI) and ch. 14 (continuous deployment).
- Helm docs: [Chart hooks](https://helm.sh/docs/topics/charts_hooks/),
  [Chart tests](https://helm.sh/docs/topics/chart_tests/),
  [helm lint](https://helm.sh/docs/helm/helm_lint/).
- kubeconform: <https://github.com/yannh/kubeconform> · helm-unittest:
  <https://github.com/helm-unittest/helm-unittest> · Chart Testing:
  <https://github.com/helm/chart-testing>
