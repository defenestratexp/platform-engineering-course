# l08 challenge: the chart that ignores you

**Type:** break/fix. **Time:** 30-60 minutes. **Needs:** k3d cluster `practice` (`kubectl`
context `k3d-practice`), Helm 3. Everything lives in namespace `m05-l08`, release `greeter`.
If Helm is missing, `setup.sh` and `verify.sh` exit 2 (not runnable).

## The ticket

> **WEB-402** · Priority: high
>
> The `greeter` chart (`chart/greeter`) has been "working" for months, but nobody trusts it:
>
> - We deployed with `--set greeting="Welcome back"` and the page still says `hello`.
> - We asked for 3 replicas with `--set replicaCount=3` and got 2.
> - When someone does fix the page text by hand, the pods keep serving the old text until
>   somebody deletes them.
> - Security flagged that the upstream API token shows up in `kubectl get configmap -o yaml`.
>   Everyone on the team can read ConfigMaps; only the deploy pipeline may read Secrets.
>
> The pipeline runs `helm upgrade greeter ./chart/greeter --set-string greeting=... --set-string
> apiToken=... --set replicaCount=... --wait`. Fix the chart so that does what it says.

## Setup

```bash
./setup.sh
```

Installs the chart from `chart/greeter` as release `greeter` in `m05-l08`.

## Done when

- `helm upgrade` of `chart/greeter` with `greeting`, `apiToken` and `replicaCount` set
  applies all three.
- A `helm upgrade` that changes only the greeting replaces every pod, and every pod then
  serves the new greeting.
- Each pod still gets the token in the environment variable `API_TOKEN`, but no ConfigMap in
  the namespace contains it; it comes from a Secret.
- The Deployment and Service are still named `greeter`, the container still `web`, and the
  release ends `deployed`.
- `./verify.sh` prints PASS. It runs the pipeline's `helm upgrade` twice with fresh values
  and checks the pods, the pages they serve, and where the token lives.

## Rules

- Fix the chart, not the live objects: the next upgrade would overwrite hand edits anyway.
- Use `helm template` to see what the chart renders before you upgrade. Compare what you
  pass in with what comes out.
- Run your own `helm upgrade` and check the result yourself before running `verify.sh`.
- Don't edit `verify.sh`.

## Clean up

```bash
./teardown.sh
```

Uninstalls the release and deletes the namespace.
