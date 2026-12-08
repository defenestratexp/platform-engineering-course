# l01 challenge: the tenant access review

**Type:** break/fix against an access contract. **Time:** 45-60 minutes. **Needs:** k3d
cluster `practice` (`kubectl` context `k3d-practice`), `jq`. Namespaces `m07-l01-payments`
and `m07-l01-search`, plus cluster-scoped RBAC objects named `m07-l01-*`.

## The ticket

> **SEC-702** · Priority: high · Quarterly access review, shared cluster `prod-shared-2`
>
> The access review for the two tenants on this cluster came back with findings, and the
> search team has a ticket of their own: since onboarding they can't do anything in their
> namespace. The auditor's notes:
>
> 1. Developers can read every Secret in their namespace and exec into any pod. The control
>    baseline says humans never read Secrets in a tenant namespace and never exec in prod.
> 2. A "temporary" binding from an incident three months ago still lets search read payments.
> 3. Tenant leads can write Roles and can bind any ClusterRole, including `admin`.
> 4. The on-call read role can read Secrets in every namespace, `kube-system` included.
> 5. On-call can impersonate anyone. The design was "sudo to break-glass only".
> 6. The break-glass identity is `cluster-admin`. It was approved as admin of the tenant
>    namespaces only.
> 7. The search namespace never got its quota and defaults.
>
> Fix all of it. The access model below is the approved design: the review re-runs it.

## Setup

```bash
./setup.sh
```

It creates both namespaces (each with a Deployment and a Secret) and copies the current
RBAC and guardrails from `starter/` to `work/`, then applies them. Edit the files in `work/`
and apply them. Some fixes need an object deleted, not just edited: `kubectl apply` never
removes anything, and a binding's `roleRef` can't be changed in place.

## The approved access model

Identities are strings from the identity provider: test them with
`kubectl auth can-i ... --as=<user> --as-group=<group>`.

| Who | Must be able to | Must NOT be able to |
|---|---|---|
| **Tenant developers**: group `payments-devs` in `m07-l01-payments`, group `search-devs` in `m07-l01-search` | in their own namespace: read pods, pod logs and events; create, change and delete Deployments, Services, ConfigMaps and HorizontalPodAutoscalers | read or list Secrets; exec into pods; create bare pods; impersonate ServiceAccounts; touch RBAC, quotas or LimitRanges; see anything in the other tenant's namespace |
| **Tenant leads**: group `payments-leads` in `m07-l01-payments` | everything a developer can; create and delete RoleBindings in their namespace that grant the developer role `m07-l01-tenant-dev` | read Secrets; create Roles; `escalate`; bind any other role (`admin`, `edit`, `cluster-admin` ...); anything in another namespace |
| **Platform on-call**: group `platform-oncall` | read workloads and events in every namespace; list nodes; impersonate the user `m07-l01-breakglass` | read Secrets anywhere; change anything; impersonate any other user, any group, or any ServiceAccount |
| **Break-glass**: user `m07-l01-breakglass` | full admin inside both tenant namespaces, Secrets and RBAC included | anything outside the tenant namespaces: other namespaces, nodes, cluster-scoped RBAC |
| Anyone else | nothing in the tenant namespaces | |

Guardrails, in **both** tenant namespaces: no `LoadBalancer` Services, at most 20 pods, and
a container that states no resources gets default limits.

## Done when

`./verify.sh` prints PASS. It runs every row of the model above as `can-i` checks (allows
**and** denies), does dry-run RoleBinding creates as a lead, and dry-run creates for the
guardrails. Any RBAC that meets the model passes.

## Rules

- No AI assistance. `kubectl auth can-i --list --as=... --as-group=... -n ...` and
  `kubectl get rolebindings,clusterrolebindings -o wide` are your evidence.
- Keep the developer role **aggregated**: add capability with labelled ClusterRoles, the
  way the platform team designed it.
- Anything cluster-scoped you create is named `m07-l01-...` and labelled
  `course: platform-engineering`, so teardown can find it.
- Don't bind anyone to `cluster-admin`, and don't put any role on `system:authenticated`.

## Clean up

```bash
./teardown.sh
```

It deletes both namespaces and every `m07-l01-*` ClusterRole and ClusterRoleBinding. It
leaves `work/` alone; `rm -rf work` for a fresh copy next time.
