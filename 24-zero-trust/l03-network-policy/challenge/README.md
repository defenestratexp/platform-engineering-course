# l03 challenge: segmented on paper

**Type:** break/fix to a contract. **Time:** 30-45 minutes. **Needs:** the k3d cluster
`practice` (context `k3d-practice`). Namespaces `m24-l03`, `m24-l03-tools` and
`m24-l03-ext`.

## The ticket

> **NET-2403** · Priority: high
>
> The "zero trust networking" PR for the shop went out this morning (`work/policies.yaml`).
> Since then:
>
> - The frontend can't reach the api at all.
> - Security ran their scanner from the shop's tools namespace: the `debug` Deployment
>   there gets answers from the api's pod. (It was copied from the frontend's manifest,
>   labels and all.)
> - The scanner in another namespace could not reach anything in the shop, but the shop's
>   pods can reach the scanner, so a compromised pod could send data anywhere in the
>   cluster.
>
> Fix the policies so the shop has exactly the flows it needs.

## Setup

```bash
./setup.sh
kubectl --context k3d-practice -n m24-l03 get pods,svc,networkpolicy
```

| Namespace | Labels | Pods |
|---|---|---|
| `m24-l03` | `team=shop` | `frontend` (calls api), `api` (calls db), `db` |
| `m24-l03-tools` | `team=shop` | `debug` (labelled `app=frontend`) |
| `m24-l03-ext` | | `probe`, standing in for the rest of the cluster |

Every pod serves its own name over HTTP (busybox `httpd`): frontend and api on 8080, db on
5432. Services: `api` (port 80 to the pod's 8080), `db` (5432), `frontend` (80 to 8080).
Each pod has `wget` and `nslookup`, so you can test from inside, e.g.
`kubectl --context k3d-practice -n m24-l03 exec deploy/frontend -- wget -qO- -T 3 http://api/`.

Your file is `work/policies.yaml`; apply it with `kubectl --context k3d-practice apply -f work/policies.yaml`
(and delete policies you no longer want: `apply` doesn't remove objects you take out of
the file).

## The contract

Exactly these flows work, by Service name:

- frontend → api (`http://api/`)
- api → db (`http://db:5432/`)

Everything else is refused, including:

- frontend → db; anything else → api or db
- pods in other namespaces → any pod in `m24-l03`, **whatever labels they wear**
- any pod in `m24-l03` → pods in other namespaces
- db → anything (the database makes no outbound connections)
- a **new** pod in `m24-l03`, with labels no policy mentions: no ingress, no egress

## Done when

`./verify.sh` prints PASS. It makes real connections between the pods (by name and by pod
IP), and creates and deletes a throwaway pod in `m24-l03` to test the default.

## Rules

- No AI assistance. `kubectl explain networkpolicy.spec --recursive`, 06/l06 and the
  Kubernetes docs are your references.
- Change only NetworkPolicies in `m24-l03`. Don't change the pods, Services or namespace
  labels.
- In `MY-NOTES.md`, write the flow inventory first, then the policies.

## Clean up

```bash
./teardown.sh       # deletes the three namespaces; work/ is kept
```
