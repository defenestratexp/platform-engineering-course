# l02 challenge: the catalog chart, as its users found it

**Type:** break/fix to a contract. **Time:** 45-75 minutes. **Needs:** k3d cluster
`practice` (`kubectl` context `k3d-practice`), Helm 3.14+ or 4.x, `jq`, Python 3 with
PyYAML. Namespace `m23-l02`; `verify.sh` installs and removes a release named `web` there.

## The ticket

> **PLAT-512** · Priority: medium
>
> `chart/catalog` is the platform's chart for the catalog web tier, used by four teams. The
> bug reports so far:
>
> 1. Search team: "we set `featureFlags.search: false` and search is still on."
> 2. EU team: "adding anything to `extraEnv` breaks the render with a YAML error."
> 3. Docs team: "`config.publicURL` is documented as accepting `{{ .Release.Name }}`, but
>    the app gets the braces literally."
> 4. Blue/green team: "with our long release names the install is rejected: a name is too
>    long."
> 5. Everyone: "typos in values (`replicaCount: three`, `service.type: Loadbalancer`, an
>    empty image repository, `search: "no"`) get all the way to the API server, or worse,
>    deploy. We want them refused at render time, with the bad value named."
> 6. The install notes give a `port-forward` command for a Service that doesn't exist.

## Setup

```bash
./setup.sh
```

It only creates the namespace. Work on `chart/catalog` with `helm template`, `helm lint`
and `helm install --dry-run`, and install it into `m23-l02` as often as you like.

## The contract

- `helm lint --strict` passes with the defaults.
- `featureFlags.*` are booleans. Each reaches the container as a string env var
  (`FEATURE_SEARCH="false"`), and `false` stays `false`.
- `extraEnv` (a list of `{name, value}`) is appended to the web container's env. Values are
  strings exactly as given (`"0300"` stays `0300`).
- `config.publicURL` is rendered as a template with the release as context: release `shop`
  with the default gives `https://shop.example.com`.
- Any release name Helm accepts produces object names and label values that are valid
  Kubernetes names (DNS labels, at most 63 characters), and the API server accepts them.
- These are refused by `helm template` itself, with the value's name in the error:
  an empty `image.repository`; a non-integer `replicaCount`; a `service.type` other than
  `ClusterIP`, `NodePort`, `LoadBalancer`; a non-boolean feature flag.
- The install notes print a `port-forward` command naming the Service the release created.

## Done when

`./verify.sh` prints PASS. It renders the chart about ten ways and checks the objects and
error messages, then installs release `web` for real, checks the running pod's environment
and the notes, and uninstalls it.

## Rules

- No AI assistance. The Helm docs on templates, functions and schema files, plus
  `helm template --debug`, are what you need.
- Keep the values interface: same keys, same defaults. Users' values files must keep working.
- Don't hard-code anything the contract says comes from values or the release.

## Clean up

```bash
./teardown.sh
```
