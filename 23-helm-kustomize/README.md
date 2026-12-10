# 23 Helm and Kustomize in depth

Releases and their state, chart authoring, dependencies and OCI registries, chart testing and
hooks, Kustomize overlays and components, and the upgrade traps that decide whether a
packaging change ships. _(Butcher, Farina & Dolitsky; Domingus & Arundel; Rosso et al.)_

[05 l08](../05-kubernetes-core/l08-config-packaging/) introduced Helm and Kustomize: a chart,
a release, a base and an overlay. This module is the working depth a platform team needs to
own shared charts and deploy config: what Helm stores and does on every upgrade, how to write
templates that fail loudly on bad input, how chart families are versioned and published (to
Artifact Registry on GCP), how to gate chart changes in CI, how Kustomize builds its output,
and how GitOps tools change all of the above. It builds on
[10](../10-cicd-gitops/) (pipelines and Argo CD) and doesn't repeat it.

Cluster challenges run on the k3d `practice` cluster in their own `m23-*` namespaces; the one
cluster-scoped object (a CRD in l06) is labelled `course=platform-engineering` and removed by
its `teardown.sh`. l03 needs no cluster: it runs a local OCI registry in a Docker container
bound to `127.0.0.1`. Nothing in this module needs a cloud account.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Helm releases: revisions, state, upgrades and failed releases](l01-helm-releases/) | break/fix: a release locked by a killed upgrade, a failed rollout to diagnose, and a replica count that only ever lived in a `--set`; ship 1.1 without losing history | k3d `practice`, Helm, jq |
| l02 | [Writing charts: templates, values, schemas and helpers](l02-writing-charts/) | break/fix to a contract: six bug reports against a shared chart (booleans, whitespace, `tpl`, 63-character names, a values schema, notes) | k3d `practice`, Helm, jq, Python 3 + PyYAML |
| l03 | [Chart dependencies, library charts and OCI registries](l03-dependencies-and-oci/) | break/fix and publish: a dependency range, aliased subchart values, a dead condition, `global`, `appVersion`; graded on what a consumer pulls from the registry | Helm, Docker, jq, Python 3 + PyYAML |
| l04 | [Testing charts: lint, schema checks, unit tests, chart tests and hooks](l04-testing-charts/) | build: a CI gate that must stop six broken copies of a chart and pass the good one, and a `helm test` that fails when the Service is broken | k3d `practice`, Helm, jq, Python 3; kubeconform and helm-unittest (pinned downloads via `tools.sh`) |
| l05 | [Kustomize in depth: bases, overlays, components, patches and generators](l05-kustomize/) | break/fix to a contract: prod doesn't build, would ship the dev image, has the wrong log level, the HPA is in the wrong overlay, config changes don't roll pods | k3d `practice`, kubectl 1.27+, jq, Python 3 + PyYAML |
| l06 | [Choosing and operating: Helm vs Kustomize, GitOps rendering, and upgrade traps](l06-choosing-and-operating/) | break/fix: a reviewed chart upgrade that can't go out (Secret ownership, an immutable selector, a CRD field that never arrives, a breaking rename); ship it in place with no downtime | k3d `practice`, Helm, jq |

Order: l01 → l02 → l03 → l04; l05 can come any time after l01; l06 last.

## Tool versions

Tested with Helm 3.22, kubectl 1.37 (embedded Kustomize v5.8), k3s 1.35, kubeconform 0.8.0,
helm-unittest 1.3.0 and the `registry:3.0.0` image. Helm 4 differences (server-side apply,
renamed flags, plugin post-renderers) are called out where they matter; the commands in this
module work on Helm 3.14+ and 4.x. l04's `tools.sh` downloads pinned, checksummed kubeconform
and helm-unittest into the challenge's `.cache/` when they aren't installed; nothing is
installed system-wide.
