# l01 challenge: plan the 1.35 upgrade, then survive the drain

**Type:** build to a contract (part A, offline) and break/fix (part B, k3d). **Time:** 60-90
minutes. **Needs:** Python 3, kubectl, the k3d cluster `practice` with at least two nodes.
No cloud account.

## The ticket

> **PLAT-5120** · Upgrade shop-prod-use1 to 1.35 before the holiday freeze
>
> Regional cluster, REGULAR channel, control plane on 1.34. Four node pools, one of which
> (`legacy-batch`) had auto-upgrades blocked a year ago and is still on 1.32. Write the
> upgrade plan: target version, the order of steps, an upgrade strategy per pool that fits
> our quota, a maintenance window, and the exclusion for the freeze. Everything you need is in
> `cluster-facts.json`.
>
> Also: last quarter's node upgrade caused a storefront outage. Nobody touched the
> storefront; GKE just drained a node. Make sure it can't happen again.

## Part A: the plan (offline)

Fill in every `null` in `work/upgrade-plan.json`:

| Field | Meaning |
|---|---|
| `target_version` | the exact GKE version the control plane goes to |
| `steps` | ordered list; each is `{"target": "control-plane" or a pool name, "minor": "1.35"}`: that component is upgraded to that minor version. A pool may appear more than once. |
| `pools.<name>.strategy` | `SURGE` or `BLUE_GREEN` |
| `pools.<name>.max_surge`, `max_unavailable` | surge settings, as GKE applies them (read l01's README on how they work across zones) |
| `pools.payments.node_pool_soak_seconds` | blue-green soak time |
| `maintenance_window` | `start_utc` (`"HH:MM"`), `duration_hours`, `days` (`["MO", "TU", ...]`), a weekly recurring window |
| `exclusion` | `start`, `end` (`YYYY-MM-DD`) and `scope`: one of `NO_UPGRADES`, `NO_MINOR_UPGRADES`, `NO_MINOR_OR_NODE_UPGRADES` |

`verify.sh` simulates the plan against the facts: GKE's version rules and supported skew
after every step, the quota each strategy would consume, each pool's requirement, the team
rules, GKE's rules for maintenance windows, and the freeze. It tells you which field is wrong,
not what the right value is.

## Part B: the drain (k3d)

`setup.sh` deploys the storefront (`web`, as it runs today) and a `load` pod that requests
`http://web/` every 200 ms and logs `ok` or `FAIL` into namespace `m09-l01`. Your copy of the
manifests is `work/manifests/web.yaml`.

`verify.sh` plays what a surge upgrade does to the nodes: for every node that hosts a `web`
pod, one node at a time, it cordons the node, evicts the `web` pods from it (`kubectl drain
--pod-selector=app=web`; **only** `web` pods, nothing else on your cluster), waits up to 90
seconds, uncordons the node, and waits for `web` to be fully available. Then it reads the load
log. **Every request during the drill must succeed.**

Do the drill by hand first, the way verify will, and watch what happens:

```bash
kubectl -n m09-l01 logs -f load            # in a second terminal
kubectl -n m09-l01 get pods -o wide        # which node is web on?
kubectl drain NODE --pod-selector=app=web --ignore-daemonsets --delete-emptydir-data --timeout=60s
kubectl uncordon NODE                      # ALWAYS, even if the drain failed
```

Change `work/manifests/web.yaml`, `kubectl -n m09-l01 apply -f work/manifests/web.yaml`,
repeat. Expect more than one problem; fix them one at a time.

## Done when

`./verify.sh` prints PASS: part A's plan is consistent with every fact, and part B's drill
records zero failed requests. `verify.sh` uncordons every node it cordoned, even when it fails
or you interrupt it.

## Rules

- Don't edit `cluster-facts.json`, `manifests/load.yaml` or `verify.sh`. Keep the `web`
  name, the `app: web` label and the image.
- **Uncordon every node you cordon.** The practice cluster is yours; leaving a node cordoned
  breaks every other lesson. `./teardown.sh` lists any node still cordoned.
- Fill in `MY-NOTES.md`, including how the same upgrade would go on EKS.

## Clean up

```bash
./teardown.sh     # deletes namespace m09-l01 and work/, reports cordoned nodes
```
