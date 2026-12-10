# l04 challenge: a CI gate that actually gates

**Type:** build to a contract. **Time:** 60-90 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), Helm 3.14+ or 4.x, `jq`, Python 3, network access the
first time (`./tools.sh` downloads pinned kubeconform 0.8.0 and helm-unittest 1.3.0 into
`.cache/` if you don't have them; kubeconform fetches Kubernetes schemas when it runs).
Namespace `m23-l04`, release `ratings`.

## The ticket

> **PLAT-640** · Priority: medium
>
> Last quarter the `ratings` chart broke production three times, every time with a green
> pipeline: a PDB that silently stopped rendering, a TLS block lost from the Ingress, and an
> API version the new cluster no longer served. The pipeline's whole chart check is
> `helm lint`. And `helm test` has never failed, not even during the outage when the
> Service pointed at the wrong port.
>
> Build a CI gate for the chart (`work/ci.sh`), and a `helm test` that fails when users
> can't reach the app.

## Setup

```bash
./setup.sh
./tools.sh       # optional: fetch kubeconform and helm-unittest if you don't have them
```

`setup.sh` creates the namespace and copies the starter gate to `work/ci.sh`.
`ci.sh` can load the tools with `. "$(dirname "$0")/../tools.sh"` and then
`need_kubeconform` (sets `$KUBECONFORM`) and `need_helm_unittest` (makes
`helm unittest` work).

## The contract

**The gate.** `work/ci.sh [chart dir]` exits 0 when the chart may be merged and non-zero
when it may not. It must:

- pass `chart/ratings` exactly as shipped;
- fail a chart whose template doesn't parse;
- fail a chart that renders an object the Kubernetes 1.35 schema rejects, including an
  API version that no longer exists;
- fail a chart that changes behaviour the platform relies on: the PodDisruptionBudget
  exists whenever `replicaCount` is above 1; when `ingress.enabled` and
  `ingress.tls.enabled` are true the Ingress terminates TLS for `ingress.host` with
  `ingress.tls.secretName`; pods always set `runAsNonRoot: true`.

**The chart test.** `helm test ratings` must pass on a healthy release, and can be run
again straight away. It must fail when the Service doesn't route to a working pod. A test
pod that passed must not be left behind; one that failed must be kept, for its logs.

## Done when

`./verify.sh` prints PASS. It runs `work/ci.sh` on a copy of the chart as shipped and on
six broken copies it makes itself (it never reads your script or tests), then installs
the chart, runs `helm test` twice, breaks the Service's `targetPort` and runs it again.

## Rules

- No AI assistance. `helm lint --help`, `helm template --help`, the kubeconform README, the
  helm-unittest docs and the Helm docs on chart tests and hooks are what you need.
- Add files only: unit tests under `chart/ratings/tests/`, chart tests under
  `chart/ratings/templates/tests/`, values sets under `chart/ratings/ci/`. Don't change
  `Chart.yaml`, `values.yaml` or the other templates: they are what's being tested, and
  `verify.sh` refuses to grade a changed chart.
- A gate that only works for these six faults is not the point. Write the checks you'd want
  on every chart.

## Clean up

```bash
./teardown.sh
```

It removes the release and the namespace. `work/` and `.cache/` stay.
