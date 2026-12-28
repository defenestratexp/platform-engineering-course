# l03 The network tier: segmentation with NetworkPolicy

By the end you can design micro-segmentation for a namespace the zero-trust way (default
deny in both directions, then one explicit allow per real flow), prove it with a
connectivity matrix instead of by reading YAML, and explain precisely why a label- or
IP-based policy is a useful fence but not an identity check.

[06/l06](../../06-kubernetes-networking/l06-network-policy/) taught the NetworkPolicy API:
rule syntax, the AND/OR selector trap, DNS in a default-deny baseline, and how k3s
enforces policy with kube-router. This lesson doesn't repeat that. It asks what the
network tier contributes to zero trust, and what it can't.

## Why it matters on a platform team

SP 800-207A calls for a **network tier** under the identity tier: even if every service
authenticates every request, segmentation limits what a compromised pod can even *try*:
the database's port, the metadata server, the internet for exfiltration, the API server.
Platform teams usually own the baseline (default deny in every tenant namespace, DNS and
monitoring allowed) and review the allows each team adds. Getting it wrong either breaks
production on rollout or leaves a namespace "segmented" on paper while a copied label
walks straight through.

## Concepts

### What segmentation is for in a zero-trust design

Segmentation answers "assume breach": if this pod is compromised, what can it reach?
Without policy, the answer in Kubernetes is every pod in the cluster on every port, plus
whatever the node can reach. With a good baseline, the answer is the handful of flows the
workload needs. That shrinks the **blast radius**, makes scanning and lateral movement
noisy, and blocks whole attack classes:

- **Lateral movement** to databases, caches and admin endpoints of other services.
- **Exfiltration and command-and-control** through unrestricted egress.
- **Credential theft** from the cloud metadata server (`169.254.169.254`) by pods that
  shouldn't use the node's identity.

It does **not** answer "who is calling?". A NetworkPolicy matches pods by **labels** and
namespaces by **labels**, and enforcement happens on **IP addresses** the plugin maps
those to. That's the limit the rest of this lesson is about.

### The design method: inventory, deny, allow, test

1. **Inventory the flows.** For each workload: who calls it, on which port; what it calls
   (other services, DNS, external APIs). Service maps from a mesh or flow logs help; so
   does reading the code's config.
2. **Default deny, both directions,** for every pod in the namespace (`podSelector: {}`,
   `policyTypes: [Ingress, Egress]`). Ingress-only defaults are common and leave egress
   (exfiltration, metadata, scanning) wide open.
3. **Allow DNS** egress to the cluster DNS pods, scoped to the pods that need it, on UDP
   and TCP 53.
4. **One allow per flow, on both ends:** an egress rule on the caller and an ingress rule
   on the callee, each naming the peer as precisely as you can and the **pod's** port
   (policy is evaluated after the Service's DNAT, so it sees `targetPort`, not the Service
   port).
5. **Test the matrix.** For every pair that should connect, connect; for a sample of pairs
   that shouldn't, connect and expect failure, including from a **new** pod with labels no
   policy knows (it must be denied both ways) and from **other namespaces**.

### Selecting peers precisely

The peer in a rule is the part that matters most. From weakest to strongest:

| Peer | Matches | Problem |
|---|---|---|
| `ipBlock: 10.0.0.0/8` | any address in the range | pod IPs are reused; this is the old perimeter |
| `namespaceSelector: {matchLabels: {team: shop}}` | every pod in every namespace labelled `team=shop` | anyone who can label a namespace, or create one with that label, is in |
| `podSelector: {matchLabels: {app: frontend}}` (alone) | pods with that label **in the policy's own namespace** | anyone who can create a pod in this namespace can wear the label |
| `namespaceSelector` (by `kubernetes.io/metadata.name`) **and** `podSelector` in one peer | that label in that one namespace | as good as labels get |

Two details:

- `kubernetes.io/metadata.name` is set by the API server on every namespace and can't be
  changed, so selecting namespaces by it is safer than by team labels people can edit.
- Two list items (`- namespaceSelector` / `- podSelector`) are **OR**; one item with both
  keys is **AND**. A rule meant as "frontend pods in our namespace" written as two items
  lets in *every pod in every matching namespace*. (06/l06 drills this; it's still the
  most common hole in real policies.)

### Why labels and IPs are not identity

A NetworkPolicy "allow from `app=frontend`" really means "allow from whatever IP addresses
currently belong to pods carrying the label `app=frontend`". Labels are metadata that
anyone with `create` or `patch` on pods (or on Deployments) in that namespace can set.
So:

- A debug Deployment copied from the frontend's manifest **is** the frontend, as far as
  the network is concerned.
- A compromised CI token that can deploy to the namespace can create a pod with any label.
- Between the pod's deletion and the plugin's update, its IP can belong to someone else
  (short, but real at scale and with slow controllers).
- Nothing is cryptographic: no key proves the packet came from the workload it claims.

Compare the identity tier: a SPIFFE ID in an X.509-SVID (l02) or a mesh certificate (l04)
is issued only after attestation, is bound to a private key that never leaves the pod, and
is checked per connection by the receiving side. Labels still matter (they decide *which*
pods get policy), but the "who is calling" decision belongs to identity.

So use both: the network tier to make the reachable surface small, the identity tier to
authorize each request on it. Control who can set labels (RBAC on pod and Deployment
writes, admission policy forbidding certain labels outside certain namespaces) if labels
are part of your security model.

### Egress: the half people forget

- **To the cluster:** only the services the workload calls, plus DNS.
- **To the metadata server:** block `169.254.169.254/32` for everything that shouldn't
  have the node's credentials. (On GKE, Workload Identity's metadata server does this job
  for credentials; the block is still sensible defence in depth.)
- **To the internet:** standard NetworkPolicy only knows IP blocks, which is hopeless for
  SaaS APIs behind CDNs. Options: an egress gateway or proxy that allows by hostname, or a
  plugin-specific FQDN policy (Cilium's `toFQDNs`, Calico's domain names, GKE's FQDN
  network policy). Be clear in reviews which you use; "egress restricted" with
  `0.0.0.0/0` allowed is not restricted.
- **To the API server:** most pods need none. Those that do (operators, controllers)
  should have it explicitly.

### Cluster-wide guardrails

Namespaced NetworkPolicy is written by namespace owners, who can also delete it. For a
baseline that tenants can't remove, use the plugin's cluster-scoped policy (Calico
`GlobalNetworkPolicy`, Cilium `CiliumClusterwideNetworkPolicy`) or the Kubernetes Network
Policy API's admin-tier resources (still evolving; check the
[network-policy-api](https://network-policy-api.sigs.k8s.io/) project for its current API
and which plugins support it). Typical guardrails: deny the metadata server, deny
cross-tenant traffic, always allow monitoring scrapes and DNS.

### Seeing it work

Policy you can't observe drifts. Useful signals:

- **Connectivity tests in CI** against a test cluster, like this lesson's `verify.sh`.
- **Flow and policy logs:** GKE Dataplane V2 network policy logging, Cilium Hubble, Calico
  flow logs. Denied flows after a deploy are either an attack or a missing allow.
- **Policy-aware diff in review:** render what changes in the matrix, not only the YAML.

## Try it

You need the k3d `practice` cluster. This creates namespace `m24-try`.

```bash
alias k='kubectl --context k3d-practice'
k create namespace m24-try
k -n m24-try run api --image=busybox:1.36.1 --labels=app=api --command -- \
  sh -c 'mkdir -p /www && echo api > /www/index.html && exec httpd -f -p 8080 -h /www'
k -n m24-try run frontend --image=busybox:1.36.1 --labels=app=frontend --command -- sleep 3600
k -n m24-try run impostor --image=busybox:1.36.1 --labels=app=frontend,role=debug --command -- sleep 3600
k -n m24-try wait --for=condition=Ready pod --all --timeout=90s
API=$(k -n m24-try get pod api -o jsonpath='{.status.podIP}')
```

A default deny and one allow "from the frontend":

```bash
k -n m24-try apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny}
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: api-from-frontend}
spec:
  podSelector: {matchLabels: {app: api}}
  policyTypes: [Ingress]
  ingress:
    - from: [{podSelector: {matchLabels: {app: frontend}}}]
      ports: [{port: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: frontend-to-api}
spec:
  podSelector: {matchLabels: {app: frontend}}
  policyTypes: [Egress]
  egress:
    - to: [{podSelector: {matchLabels: {app: api}}}]
      ports: [{port: 8080}]
EOF
k -n m24-try exec frontend -- wget -qO- -T 3 "http://$API:8080/"
k -n m24-try exec impostor -- wget -qO- -T 3 "http://$API:8080/"
```

Both print `api`. The impostor wears the label, so the network can't tell them apart.
That's the gap l04 closes with identities. Now check that egress really is denied, DNS
included (there's no DNS allow yet):

```bash
k -n m24-try exec frontend -- nslookup kubernetes.default
```

It fails: `connection timed out; no servers could be reached`, and on k3s's kube-router
also `write to '10.43.0.10': Connection refused`. A workload that needs names needs the
DNS allow from 06/l06.

**Clean up:** `k delete namespace m24-try`.

## Common mistakes

- **Ingress-only default deny.** Egress stays open: exfiltration, scanning, metadata.
- **Allowing the Service port instead of the pod port.** The policy sees the pod's port
  after DNAT; allowing `80` when the container listens on `8080` blocks the real traffic.
- **Two peers where one was meant** (OR instead of AND), so a whole set of namespaces is
  admitted.
- **Selecting namespaces by editable labels** like `team` or `env`.
- **Forgetting DNS** after adding egress deny, then "fixing" it with an allow-all egress.
- **Treating "segmented" as "authenticated".** A peer that matches the labels gets in,
  whoever deployed it.
- **Assuming the plugin enforces it.** Some CNIs ignore NetworkPolicy entirely; check
  (06/l06 shows how).

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Enforce Kubernetes NetworkPolicy | GKE Dataplane V2 (Cilium-based), or Calico on older clusters | VPC CNI network policy agent, or Calico/Cilium |
| Policy by workload identity at the VM/network layer | VPC firewall rules and network firewall policies targeting **service accounts** or **secure tags** (IAM-governed), not IP ranges | security groups referencing other security groups; security groups for pods |
| Org-wide guardrails | hierarchical firewall policies | AWS Network Firewall, Firewall Manager |
| Hostname-based egress | FQDN network policies on GKE; Secure Web Proxy | Network Firewall domain lists; egress proxies |
| Flow visibility | VPC Flow Logs, Dataplane V2 network policy logging | VPC Flow Logs |

Firewall rules that target a **service account** or a **tag bound by IAM** are the cloud's
closest thing to identity at the network layer: who can attach that service account or tag
is controlled by IAM, unlike an IP range. [18/l03](../../18-gcp-foundations/l03-networking/)
covers GCP firewalls in depth.

## Check yourself

1. What does the network tier contribute to a zero-trust design, in one sentence, and what
   can't it do?
2. Your namespace has an ingress-only default deny. Name two things a compromised pod can
   still do.
3. A Service maps port 80 to `targetPort: 8080`. Which port goes in the NetworkPolicy, and
   why?
4. Why is selecting namespaces by `kubernetes.io/metadata.name` safer than by a `team`
   label?
5. Someone deploys a debug pod with the frontend's labels into the frontend's namespace.
   Does `allow from app=frontend` stop it? What would?
6. How do you restrict egress to one SaaS API whose addresses change daily?

<details>
<summary>Answers</summary>

1. It limits what each workload can reach (blast radius, lateral movement, exfiltration);
   it can't verify who is calling, because it matches labels and IPs, not identities.
2. Any two of: connect out to other services or pods, reach the metadata server, send data
   to the internet, scan the cluster network.
3. 8080: policy is enforced after the Service's DNAT, on the pod's real port.
4. The API server sets it and it can't be changed; team labels can be added by anyone who
   can edit or create namespaces.
5. No: the pod carries the label, so it matches. Identity-based authorization (mesh mTLS
   with a policy by principal) stops it at the request; RBAC and admission control over
   who can create pods with those labels (or run as that ServiceAccount) narrow it further.
6. Not with standard NetworkPolicy. Use an egress proxy or gateway that allows by hostname,
   or the plugin's FQDN policy (on GKE, FQDN network policies).

</details>

## Practice more

- [06/l06's challenge](../../06-kubernetes-networking/l06-network-policy/challenge/) and the
  [06 drills](../../06-kubernetes-networking/README.md) for policy mechanics.

## The challenge

[challenge/README.md](challenge/README.md): the "zero trust networking" PR shipped, the
frontend can't reach the api, and a debug tool in another namespace can.

## Further reading

- *Zero Trust Networks*, 2nd ed. (Rais, Morillo, Gilman & Barth, O'Reilly 2024).
- Kubernetes: [Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/).
- NIST [SP 800-207A](https://csrc.nist.gov/pubs/sp/800/207/a/final): the network tier and
  why it sits under the identity tier.
- [Network Policy API](https://network-policy-api.sigs.k8s.io/) (cluster-scoped policy).
- Google Cloud: [GKE network policy](https://cloud.google.com/kubernetes-engine/docs/how-to/network-policy),
  [FQDN network policies](https://cloud.google.com/kubernetes-engine/docs/how-to/fqdn-network-policies),
  [firewall rules with service accounts and secure tags](https://cloud.google.com/firewall/docs/tags-firewalls-overview).
- AWS: [EKS network policies](https://docs.aws.amazon.com/eks/latest/userguide/cni-network-policy.html).
