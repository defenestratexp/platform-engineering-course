# l02 challenge: the troubleshooting gauntlet

**Type:** break/fix, timed, several faults at once. **Time:** aim for under 30 minutes for
five faults. **Needs:** the k3d cluster `practice`, kubectl, Python 3.

## The page

> It's 02:10 and you're the platform on-call. Several teams' apps in the cluster went
> unhealthy after last night's "small cleanup" change window. Nobody who made the changes
> is awake. Each app lives in its own `m17-<app>` namespace. Get every one of them healthy
> without weakening the guardrails the security and capacity teams put around them, and
> write down what you found.

## Setup

```bash
./setup.sh                    # 5 random faults from a pool of 13, random seed (printed)
./setup.sh --seed 4242        # repeat a particular run
./setup.sh --faults 8         # a harder run (1-13)
```

`setup.sh` prints the namespaces it created and starts the clock. Apps that aren't listed
weren't deployed this run.

## What healthy means

Every Deployment in the app's namespace is fully rolled out with every replica Ready, and:

| App | Healthy also means |
|---|---|
| `analytics` | it keeps a memory request |
| `archive` | `/data` is a PersistentVolumeClaim, and the claim is Bound |
| `batch` | it runs on the batch pool (nodes labelled `m17-gauntlet/pool=batch`), and the pool keeps its `NoSchedule` taint so nothing else lands there |
| `billing` | it keeps a liveness probe, and its containers stop restarting |
| `gateway` | (nothing extra) |
| `ledger` | `ledger-client` can call `ledger-api`; `intruder` (and anything else in the namespace) still can't |
| `orders` | the namespace keeps its ResourceQuota on `requests.cpu` and `limits.memory` |
| `pricing` | the container's `PRICE_TABLE` is the price table from the `pricing-config` ConfigMap |
| `relay` | `relay` can call `origin`; `relay`'s egress stays restricted (it must not reach `vault`) |
| `reporter` | its ServiceAccount can list ConfigMaps in its namespace, and nothing more (no Secrets, no other namespaces, no creating Pods) |
| `search` | `search-ui` reaches `search-api` through the `search-api` Service, which has endpoints |
| `session` | a PodDisruptionBudget still protects the `session` Pods, and lets a node drain evict one of them while keeping at least one up |
| `thumbnailer` | it keeps a memory limit |

The faults are not described: finding them is the exercise. Every one is a single,
realistic misconfiguration.

## Done when

`./verify.sh` prints PASS. It checks only the apps this run deployed, lists what is still
wrong in terms of the table above, and on PASS appends the date, seed, fault count and
elapsed time to the **Runs** section of `MY-NOTES.md`. Record your diagnosis for each fault
there too.

## Rules

- No AI assistance. Use `kubectl get/describe/logs/events/exec/auth can-i/explain`, and
  the docs.
- **Don't read `setup.sh` or `apps/`**: together they are the answer key. Read the cluster.
- Fix in the cluster (`kubectl edit`, `patch`, `apply`, `set`, ...). Deleting a guardrail
  (a NetworkPolicy, quota, PDB, taint or probe) is not a fix, and `verify.sh` checks for it.
- Narrate each fault in one line before you fix it: symptom, evidence, cause.
- Stalled for 15 minutes on one app? Move on to the next and come back.

## Clean up

```bash
./teardown.sh    # deletes every m17-* namespace and the batch pool's node label and taint
```

Run it before the next `./setup.sh`.
