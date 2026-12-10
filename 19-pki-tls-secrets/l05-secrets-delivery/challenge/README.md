# l05 challenge: one store, every team's secrets

**Type:** break/fix. **Time:** 60-90 minutes. **Needs:** Docker, k3d, kubectl, Helm 3,
jq, OpenSSL, about 2 GB of free memory. Runs on the k3d cluster `course-m19` (context
`k3d-course-m19`) with External Secrets Operator, shared with l04.

## The ticket

> **SEC-1402** · Priority: high
>
> Review of the platform's secret delivery before the catalog team onboards production
> data. Findings:
>
> 1. Any namespace can write an `ExternalSecret` against the shared store and get any
>    team's entry. Catalog has never needed payments' credentials; it shouldn't be able to
>    get them, and payments shouldn't be able to get catalog's.
> 2. The payments ops dashboard can read every Secret in the payments namespace.
> 3. Last month payments rotated its database password in the store and the app kept the
>    old one for a day, then broke at the next deploy.
>
> Fix the design, not just these instances. On the real platform the store is Secret
> Manager and the identities are Workload Identity principals; here the namespace
> `m19-l05-sm` stands in for the store (README of the lesson, and the comments in
> `work/manifests/10-platform-store.yaml`).

## Setup

```bash
./setup.sh
```

Creates (or reuses) the cluster with External Secrets Operator (pinned Helm chart,
checksum-verified), fills the store with generated values, and applies `work/manifests/`
(the platform's and both teams' repo; a copy of `starter/manifests/`).

| Namespace | What |
|---|---|
| `m19-l05-sm` | the secret store: one Secret per entry, value under key `value`, label `owner=TEAM` |
| `m19-l05-payments` | the payments app, its ExternalSecret, and the ops dashboard's ServiceAccount |
| `m19-l05-catalog` | the catalog app and its ExternalSecret |

```bash
alias kx='kubectl --context k3d-course-m19'
kx get clustersecretstore; kx -n m19-l05-payments get externalsecret,secret,deploy
```

## Done when

- From either team's namespace, no store it can use (namespaced or cluster-wide) returns
  the other team's entries. `verify.sh` tests this by creating ExternalSecrets in each
  namespace against every store that namespace can reach.
- No ServiceAccount in `m19-l05-payments` or `m19-l05-catalog` can `list` or `watch`
  Secrets in the store, `get` the other team's entries there, or `get`, `list` or `watch`
  Secrets in its own namespace.
- Each app reads its database password from a file, `/etc/payments/db-password` and
  `/etc/catalog/db-password`, holding the current value of its store entry
  (`payments-db-password`, `catalog-db-password`), and has it nowhere in its environment.
  No Secret in one team's namespace holds the other team's values.
- When `payments-db-password` changes in the store, the running payments pod sees the new
  value in its file within 4 minutes, without being restarted. (`verify.sh` rotates it
  for real.)
- Everything is defined in `work/manifests/` and applied from there.
- `./verify.sh` prints PASS.

## Rules

- No AI assistance.
- Don't edit the store's values by hand, except as a test you undo; `verify.sh` rotates
  them itself.
- Keep using External Secrets Operator with its Kubernetes provider: the point is the
  identity and scope design, which carries over to the Secret Manager provider as-is.
- In `MY-NOTES.md`, write the Secret Manager and IAM version of your design.

## Clean up

```bash
./teardown.sh                 # removes the m19-l05-* namespaces and ClusterSecretStores;
                              # deletes the cluster unless l04 is using it
./teardown.sh --keep-cluster
```

`work/` is left alone; `rm -rf work` for a fresh start.
