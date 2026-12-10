# l03 Chart dependencies, library charts and OCI registries

By the end you can declare and lock chart dependencies with the right version ranges,
configure subcharts (including aliased ones) from a parent, share values with `global`,
switch dependencies on and off, build a library chart, version a chart separately from the
app inside it, and publish and consume charts from an OCI registry such as Artifact Registry.

## Why it matters on a platform team

Platform teams rarely ship one chart. They ship a family: a library of shared helpers that
every service chart uses for labels and images, umbrella charts that bundle a service with
its cache or proxy, and dozens of service charts that consume both. Each of those is
versioned, published to a registry, and pulled by pipelines and GitOps tools in every
environment. Get the dependency ranges, the value plumbing or the versioning wrong and the
failure shows up far from its cause: a setting silently ignored in one subchart, or a fleet
that picks up a library change nobody tested.

## Concepts

### Declaring dependencies

Dependencies live in `Chart.yaml`:

```yaml
dependencies:
  - name: platform-lib                 # the chart's name in its repository
    version: "^1.3.0"                  # a range, not a pin
    repository: "oci://registry.example.com/charts"
  - name: redis-lite
    alias: cache                       # how this chart refers to it
    version: "0.3.x"
    repository: "file://../redis-lite" # a chart next to this one on disk
    condition: cache.enabled           # a values path that switches it on or off
```

`repository` can be an `https://` chart repository, an `oci://` registry path, a
`file://` path, or `"@name"` for a repository added with `helm repo add` (convenient on a
laptop, fragile in CI: the alias must exist on every machine).

### Ranges, the lock file, and `charts/`

Ranges follow npm-style rules:

| Range | Allows |
|---|---|
| `^1.3.0` | `>=1.3.0 <2.0.0`: new minors and patches |
| `~1.3.0` | `>=1.3.0 <1.4.0`: patches only |
| `^0.3.1` | `>=0.3.1 <0.4.0`: below 1.0, a caret only allows patches |
| `1.3.x`, `1.x` | wildcards |
| `>=1.2 <1.5` | explicit bounds |

Two commands turn ranges into files:

- `helm dependency update`: resolves each range to the newest matching version, writes
  the exact versions and a digest to **`Chart.lock`**, and downloads the archives into
  **`charts/`**.
- `helm dependency build`: downloads exactly what `Chart.lock` says. Use it in CI.

Rendering reads dependencies **only from `charts/`**. A chart with `dependencies:` and an
empty `charts/` fails (`found in Chart.yaml, but missing in charts/ directory`). Commit
`Chart.lock`; whether to commit `charts/` is a team choice (most don't, and run
`helm dependency build` before packaging). `helm package` copies `charts/` into the archive,
so consumers of a packaged chart never run a dependency step.

`can't get a valid version for 1 subchart(s)` means no published version matches the range.
Check what exists (`helm show chart`, `helm search repo --versions`) before widening it.

### Values for subcharts

A parent configures a subchart through a top-level key named after the dependency, **or
its alias if it has one**:

```yaml
# parent values.yaml
cache:            # the alias, not "redis-lite"
  maxmemory: 64mb
```

Inside the subchart those values appear as its own `.Values.maxmemory`. Anything you don't
set falls back to the subchart's `values.yaml`. A key under the chart's real name is just an
unused value: Helm doesn't warn.

The reverse direction doesn't exist by default: a parent can't read a subchart's defaults
(`import-values` can pull selected child values up into the parent), and subcharts can't
read the parent's top-level values. Two consequences:

- A template in the parent that needs to know whether the cache is on reads
  `.Values.cache.enabled`, the same key the `condition` uses. Keep them identical.
- A setting every chart in the tree needs (an image registry, a cluster domain) goes under
  **`global:`**. `.Values.global` is copied into every subchart, so
  `--set global.imageRegistry=mirror.example.com` reaches all of them, as long as each
  template actually reads `.Values.global.imageRegistry`. A top-level `imageRegistry:` in the
  parent is invisible to subcharts.

### Switching dependencies on and off

- `condition: cache.enabled`: the dependency is skipped when that values path is `false`.
  If the path doesn't exist, Helm treats the condition as absent and the dependency stays
  **enabled**, with no warning. A typo (`cache.enable`) means "always on".
- `tags: [backends]` on several dependencies plus `tags: {backends: false}` in values switches
  a group. A `condition` that resolves wins over tags.

### Library charts

`type: library` in `Chart.yaml` makes a chart that can't be installed and renders no objects.
It only provides named templates (`define`) for charts that depend on it:

```yaml
{{- define "platform-lib.image" -}}
{{- printf "%s/%s:%s" .registry .repository .tag -}}
{{- end }}
```

```yaml
image: {{ include "platform-lib.image" (dict "registry" .Values.global.imageRegistry
                                              "repository" .Values.image.repository
                                              "tag" (.Values.image.tag | default .Chart.AppVersion)) | quote }}
```

This is how a platform team gives fifty service charts identical labels, image rules and
security defaults without copying `_helpers.tpl` fifty times. Treat the library's helpers as a
public API: a renamed helper or a changed argument is a breaking change and needs a major
version, because consumers with `^1.x` ranges pick up every minor release on their next
`helm dependency update`.

### Umbrella charts vs separate releases

An **umbrella** chart bundles several charts as dependencies and installs them as one release:
one version, one upgrade, one rollback. That suits things that really do ship together (a
service and its private cache) and products you hand to outsiders. Inside an organization,
services owned by different teams are usually better as **separate releases** that find each
other through Services: they upgrade, roll back and fail independently. A common smell is an
umbrella with ten teams' services in it, where every release needs everyone's sign-off.

### version vs appVersion

| Field | Versions | Who reads it | Bump when |
|---|---|---|---|
| `version` | the chart package (SemVer, required) | Helm, ranges, registries, `helm list` | **anything** in the chart changes, including `appVersion` |
| `appVersion` | the software inside (free text, quoted) | humans, and templates that default the image tag to it | the app changes |

Registries and caches treat a chart version as immutable content. Publish two different
charts as `1.4.0` and different machines will run different things under the same name. If
templates default the image tag to `.Chart.AppVersion`, bumping `appVersion` is the
deploy, so a value that hard-codes `image.tag` quietly defeats it. `helm package
--version X --app-version Y` overrides both at package time, which suits CI that stamps
versions from git.

### Where charts live: repositories and OCI registries

A classic **chart repository** is any HTTP server with an `index.yaml` listing every chart
version and an archive per version (`helm repo index` builds the index). It's simple, but the
whole index is downloaded and cached, access control is all-or-nothing, and concurrent
publishers can overwrite each other's index.

An **OCI registry** stores charts as artifacts next to container images, with the registry's
auth, per-repository permissions and content-addressed storage. It has been the default
choice since Helm 3.8 made it stable. The commands:

```bash
helm package ./storefront                                    # storefront-1.4.0.tgz
helm push storefront-1.4.0.tgz oci://registry.example.com/charts
helm show chart oci://registry.example.com/charts/storefront --version 1.4.0
helm install shop oci://registry.example.com/charts/storefront --version 1.4.0
helm pull oci://registry.example.com/charts/storefront --version 1.4.0
```

- The push target is the **parent path**; Helm appends the chart name and uses the chart
  version as the tag. (A `+` in a version becomes `_` in the tag, since tags can't contain `+`.)
- There's no `helm repo add` and no index: you address charts directly.
- `helm registry login [host]` stores credentials (Helm 4 wants just the host name).
- Pin by digest when you must be sure of content: Helm 4 accepts
  `oci://.../storefront@sha256:...` and refuses a chart whose digest doesn't match.
- `--plain-http` for a local test registry without TLS. Never in production.

**On GCP**, Artifact Registry's Docker-format repositories are OCI registries and store charts
the same way. Authentication uses an access token:

```bash
gcloud auth print-access-token \
  | helm registry login -u oauth2accesstoken --password-stdin europe-west1-docker.pkg.dev
helm push storefront-1.4.0.tgz oci://europe-west1-docker.pkg.dev/[project]/charts
```

Grant pipelines `roles/artifactregistry.writer` on the repository and clusters (their node or
workload identity) `roles/artifactregistry.reader`. Turn on **immutable tags** for chart
repositories so a version, once pushed, can't be replaced. Config Sync and Argo CD can both
pull charts from Artifact Registry with Workload Identity, so no static credentials are
needed in the cluster.

### Provenance and signing

Two mechanisms, at the level you need on day one:

- **Helm provenance**: `helm package --sign` writes a `.prov` file, a PGP-signed record of
  `Chart.yaml` and the archive's SHA-256. `helm verify` and `--verify` on install/pull check
  integrity and signer. Mostly seen with classic repositories.
- **OCI signatures**: in a registry, charts are signed like images, typically with Sigstore
  cosign (keyless in CI, or with a KMS key), and the signature is verified by the consumer or
  by admission policy. This is the common route today, and it fits the image-signing story
  from module 11.

Either way, the point is that the cluster installs exactly what your pipeline built and
tested, not merely something with the right name and version.

## Try it

Needs Helm and Docker. Everything runs locally; the registry is bound to `127.0.0.1:5050`
(pick another port if that one is taken, and use it throughout).

```bash
cd "$(mktemp -d)"
helm create web >/dev/null
mkdir -p lib/templates
cat > lib/Chart.yaml <<'EOF'
apiVersion: v2
name: lib
type: library
version: 0.2.0
EOF
cat > lib/templates/_team.tpl <<'EOF'
{{- define "lib.teamLabels" -}}
team: {{ required "global.team is required" .Values.global.team }}
{{- end }}
EOF
cat >> web/Chart.yaml <<'EOF'
dependencies:
  - name: lib
    version: "~0.1.0"
    repository: "file://../lib"
EOF
helm dependency update web
```

**1. A range that matches nothing.** `~0.1.0` doesn't allow `0.2.0`. Change it to `~0.2.0`
and run `helm dependency update web` again, then look at `web/Chart.lock` and `ls web/charts`.

**2. Use the library and a global.**

```bash
cat > web/templates/team.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "web.fullname" . }}-team
  labels:
    {{- include "lib.teamLabels" . | nindent 4 }}
EOF
helm template w web --show-only templates/team.yaml
helm template w web --show-only templates/team.yaml --set global.team=payments
```

The first fails with the library's `required` message; the second renders `team: payments`.

**3. Subchart values and a condition.** Add the scaffold chart a second time, as an aliased
subchart:

```bash
helm create cache >/dev/null
cat >> web/Chart.yaml <<'EOF'
  - name: cache
    alias: sessions
    version: "0.1.0"
    repository: "file://../cache"
    condition: sessions.enabled
EOF
helm dependency update web >/dev/null
helm template w web --set global.team=x | grep -E '^kind|name: w-sessions' | sort | uniq -c
helm template w web --set global.team=x --set sessions.replicaCount=3 \
  | grep -A8 'name: w-sessions$' | grep replicas
helm template w web --set global.team=x --set sessions.enabled=false | grep -c sessions
```

Values reach the subchart under its alias; with `sessions.enabled=false` it disappears (the
count is 0). Try `--set cache.replicaCount=3`: nothing changes, and nothing warns you.

**4. Publish to an OCI registry and consume from it.**

```bash
docker run -d --name l03-try-registry -p 127.0.0.1:5050:5000 registry:3.0.0
helm package web
tar tzf web-0.1.0.tgz | grep charts/
helm push web-0.1.0.tgz oci://127.0.0.1:5050/charts --plain-http
helm show chart oci://127.0.0.1:5050/charts/web --version 0.1.0 --plain-http
helm template w oci://127.0.0.1:5050/charts/web --version 0.1.0 --plain-http \
  --set global.team=x | grep -c '^kind'
```

The package contains the dependencies under `charts/`, so the consumer renders it directly.

**Clean up:**

```bash
docker rm -f l03-try-registry
```

## Common mistakes

- **Subchart values under the chart's name when it has an alias.** Ignored, silently.
- **A `condition` path with a typo.** The dependency can never be switched off.
- **A top-level value where `global` was needed.** The parent sees it, subcharts don't.
- **`^0.x` ranges expected to pick up new minors.** Below 1.0 a caret only allows patches.
- **Changing a chart without bumping `version`.** Two different packages with one name;
  caches and immutable registries make it worse, not better.
- **`appVersion` bumped, image tag still hard-coded in values.** The "release" ships the old image.
- **Packaging before `helm dependency build`.** The archive has no `charts/` and fails for
  every consumer with `missing in charts/ directory`.
- **Mutable chart tags in a registry.** Someone re-pushes `1.4.0` and environments diverge.
  Use immutable tags, or pin digests.
- **`helm repo add` aliases (`@name`) in `Chart.yaml` for CI.** Works on the laptop that has
  the alias, fails everywhere else.
- **A library helper's arguments changed in a minor release.** Every `^1.x` consumer breaks
  on its next dependency update.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Chart registry | Artifact Registry (Docker/OCI format repository) | ECR (OCI) |
| Login for `helm` | `gcloud auth print-access-token \| helm registry login -u oauth2accesstoken --password-stdin [region]-docker.pkg.dev` | `aws ecr get-login-password \| helm registry login --username AWS --password-stdin [account].dkr.ecr.[region].amazonaws.com` |
| Push permission | `roles/artifactregistry.writer` | `ecr:PutImage` and related actions |
| Immutability | immutable tags setting on the repository | `imageTagMutability: IMMUTABLE` |
| GitOps pulling charts | Config Sync (`helm` source with `auth: gcpserviceaccount`) or Argo CD | Argo CD or Flux with IRSA / Pod Identity |

## Check yourself

1. A dependency says `version: "~1.2.0"` and the library team publishes 1.3.1 with a helper you
   need. What does `helm dependency update` do, and what would `^1.2.0` have done?
2. A parent chart's values set `redis:` for a dependency declared with `name: redis` and
   `alias: cache`. What does the subchart see?
3. Why doesn't `--set imageRegistry=mirror.example.com` reach subcharts, and what does?
4. What does `condition: cache.enable` do when values only have `cache.enabled`?
5. Your pipeline pushes `api-2.3.0.tgz` to `oci://[region]-docker.pkg.dev/[project]/charts`.
   What reference does a consumer install, and what tag did the registry store?
6. When would you choose an umbrella chart, and when separate releases?

<details>
<summary>Answers</summary>

1. It fails: no published version is in `>=1.2.0 <1.3.0` that has the helper (1.3.1 is
   outside the range). `^1.2.0` allows `<2.0.0`, so it would resolve to 1.3.1.
2. Only its own defaults. Its values key is the alias, `cache`; the `redis:` block is an
   unused value.
3. Subcharts only see their own key and `global`. Put it under `global.imageRegistry`, and
   make every template read `.Values.global.imageRegistry`.
4. The path doesn't exist, so Helm treats the condition as absent and the dependency is
   always enabled.
5. `oci://[region]-docker.pkg.dev/[project]/charts/api --version 2.3.0`. Helm appends the
   chart name to the path and tags the artifact with the chart version, `2.3.0`.
6. Umbrella when the parts ship and roll back together and have one owner (a service and its
   private cache, a product for outside users). Separate releases when parts are owned by
   different teams or need independent upgrades and failure domains.

</details>

## The challenge

[challenge/README.md](challenge/README.md): ship a chart release to a local OCI registry: a
dependency range that no longer resolves, subchart values that are ignored, a cache that
can't be switched off, a global that half the chart ignores, and a tag that doesn't follow
`appVersion`. Graded on what a consumer pulls from the registry.

## Further reading

- _Learning Helm_ (Butcher, Farina & Dolitsky), ch. 6 "Advanced Chart Features"
  (dependencies, ranges, `import-values`, library charts, provenance) and ch. 7 "Chart
  Repositories" (classic repositories and the origins of OCI support; the OCI commands in
  the book predate Helm 3.8 and have changed).
- _Cloud Native DevOps with Kubernetes_, 2nd ed. (Domingus & Arundel), ch. 12 (chart
  dependencies and repositories).
- Helm docs: [Chart dependencies](https://helm.sh/docs/helm/helm_dependency/),
  [Subcharts and global values](https://helm.sh/docs/chart_template_guide/subcharts_and_globals/),
  [Library charts](https://helm.sh/docs/topics/library_charts/),
  [Registries (OCI)](https://helm.sh/docs/topics/registries/),
  [Provenance and integrity](https://helm.sh/docs/topics/provenance/).
- Google Cloud: [Store Helm charts in Artifact Registry](https://cloud.google.com/artifact-registry/docs/helm/store-helm-charts),
  [Config Sync: sync Helm charts from Artifact Registry](https://cloud.google.com/kubernetes-engine/enterprise/config-sync/docs/how-to/sync-helm-charts-from-artifact-registry).
