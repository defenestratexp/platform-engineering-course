# l06 NetworkPolicy

By the end you can predict exactly which connections a set of NetworkPolicies allows, write
a default-deny baseline with the allows a real app needs (DNS included), and check that your
cluster's network plugin actually enforces it.

## Why it matters on a platform team

A Kubernetes cluster starts flat: any pod can open a connection to any other pod, in any
namespace. One compromised pod can then scan and reach every database in the cluster.
Security reviews and compliance frameworks ask for network segmentation, and on Kubernetes
that means NetworkPolicy. It is also a top cause of "it worked yesterday" outages, because a
policy that blocks traffic fails quietly: there is no error, only a refused or timed-out
connection.

## Concepts

### Default allow, and what a policy changes

With no NetworkPolicy in play, every pod accepts traffic from everywhere and may send traffic
anywhere. A **NetworkPolicy** is a namespaced object that does two things:

1. Its `spec.podSelector` **selects** pods in its own namespace. `podSelector: {}` selects
   every pod in the namespace.
2. For each direction listed in `policyTypes` (`Ingress`, `Egress`), it lists what is
   **allowed** for the selected pods.

The rule that explains almost everything:

> A pod is **isolated** for a direction as soon as **any** policy that selects it lists that
> direction. Once isolated, only traffic that **some** selecting policy allows is permitted.
> A pod that no policy selects for a direction stays fully open in that direction.

Consequences:

- **Policies are additive allow-lists.** There are no deny rules and no ordering. If any
  policy allows a connection, it's allowed. You can't write a policy that takes away
  something another policy allows.
- **A policy with no rules is a deny.** `policyTypes: [Ingress]` with no `ingress:` list
  isolates the selected pods for ingress and allows nothing.
- **Ingress and egress are independent.** Locking down ingress on `db` doesn't stop `db`
  from opening connections out. A connection from A to B must be allowed by A's egress
  *and* B's ingress, if each is isolated.
- **Replies are automatic.** Policies apply to connections, not packets. If A may connect to
  B, B's replies on that connection are allowed without a rule.

### Rule syntax

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: api-ingress
  namespace: shop
spec:
  podSelector:
    matchLabels: {app: api}          # applies to the api pods
  policyTypes: [Ingress]
  ingress:
    - from:                          # rule 1: allowed peers ...
        - podSelector:
            matchLabels: {app: web}  # web pods in THIS namespace
      ports:                         # ... on these ports
        - {protocol: TCP, port: 8080}
```

A peer (an item under `from` or `to`) is one of:

- `podSelector`: pods in the policy's own namespace.
- `namespaceSelector`: all pods in namespaces whose labels match. Every namespace carries
  the label `kubernetes.io/metadata.name: <its name>`, so you can select one by name.
- `namespaceSelector` **and** `podSelector` in the **same item**: pods matching the pod
  selector, in namespaces matching the namespace selector.
- `ipBlock`: a CIDR, with optional `except` ranges. Meant for addresses outside the
  cluster.

`ports` take a number or a named container port, a `protocol` (TCP, UDP, SCTP), and
optionally `endPort` for a range. Ports are the **pod's** ports, after any Service has
translated the address: a Service on port 80 forwarding to `targetPort: 8080` needs a policy
on 8080.

### The AND versus OR trap

One dash changes the meaning. This allows "pods labelled `app=prometheus` **in** the
`monitoring` namespace":

```yaml
  ingress:
    - from:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: monitoring}
          podSelector:
            matchLabels: {app: prometheus}
```

This allows "**any** pod in `monitoring`, **or** pods labelled `app=prometheus` in this
policy's own namespace":

```yaml
  ingress:
    - from:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: monitoring}
        - podSelector:
            matchLabels: {app: prometheus}
```

Both are valid, and `kubectl describe networkpolicy` shows the difference clearly. Read every
`from`/`to` list asking "how many dashes?": items in a list are OR, fields in one item are
AND. The same goes for `ports` against peers: within one rule, the connection must match one
of the peers **and** one of the ports. Separate rules (separate dashes under `ingress:`) are
OR'd.

### A default-deny baseline

Most platforms give every application namespace the same starting point: deny everything,
then allow what the app needs.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
```

The first thing that breaks is **DNS**. Pods look names up by sending UDP (and sometimes
TCP) port 53 to the cluster DNS Service; with egress denied, every lookup fails and every
client reports something like `bad address 'api'` or `Name or service not known`. It looks
like a total network outage. Every egress baseline needs a DNS allow:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: kube-system}
          podSelector:
            matchLabels: {k8s-app: kube-dns}
      ports:
        - {protocol: UDP, port: 53}
        - {protocol: TCP, port: 53}
```

Select the DNS **pods**, not the DNS Service's ClusterIP: policy is evaluated on the pod's
real address after the Service address has been translated, so an `ipBlock` for a ClusterIP
generally doesn't work. Check the labels on your cluster's DNS pods
(`kubectl -n kube-system get pods --show-labels`); `k8s-app=kube-dns` is the convention
CoreDNS deployments keep. If you run NodeLocal DNSCache, pods talk to a link-local address on
the node instead, and that needs its own allow.

Other things a default-deny breaks, in the order people discover them:

- **Health checks from outside the pod network.** Kubelet probes come from the node and are
  normally allowed, but cloud load balancers that send traffic straight to pods (GKE NEGs,
  AWS `ip` targets) need their health-check ranges allowed in the pod's ingress.
- **Metrics scraping** from a monitoring namespace.
- **Calls to the API server** from operators and controllers (egress to the API server
  endpoint, usually an `ipBlock` for the control-plane addresses on port 443 or 6443).
- **The cloud metadata server** (`169.254.169.254`) used by workload identity on clouds.

### Who enforces it: the network plugin

The API server stores NetworkPolicy objects; **it does nothing to packets**. Enforcement is
the job of the network plugin (CNI) or a policy agent beside it, which watches policies and
pods and programs the node's packet filter (iptables, nftables, or eBPF programs).

- If the plugin doesn't implement NetworkPolicy (plain Flannel, for example), policies are
  accepted and ignored. Nothing warns you. **Always test a policy with a real connection.**
- **k3s** (and so k3d) runs Flannel for pod networking, and embeds **kube-router's network
  policy controller** to enforce NetworkPolicy, unless the cluster was started with
  `--disable-network-policy`. You can see its iptables chains on a node:
  `docker exec k3d-practice-server-0 iptables-save | grep -c KUBE-NWPLCY`.
- **How a denial looks depends on the plugin.** On k3s's kube-router, a denied TCP connection
  is rejected, so clients see `Connection refused` straight away, which is easy to confuse
  with "nothing is listening". Plugins that drop packets instead (Calico and Cilium by
  default) make clients wait for a timeout. Know which yours does before you read an error.
- Changing a policy usually doesn't cut connections that are already established; long-lived
  connections can keep working until they reconnect.

### Beyond the standard API

Standard NetworkPolicy is deliberately small: L3/L4 only, allow-only, namespaced, no logging,
no hostnames. Plugins extend it with their own resources:

- **Cilium** (`CiliumNetworkPolicy`, `CiliumClusterwideNetworkPolicy`): explicit deny rules,
  **FQDN egress** (`toFQDNs: [{matchName: api.partner.example.com}]`, enforced by watching
  DNS answers), and **L7 rules** (allow `GET /v1/*` but not `DELETE`), plus Hubble flow logs
  that show which policy dropped what.
- **Calico** (`NetworkPolicy`, `GlobalNetworkPolicy` in its own API group): ordered policies
  with `Allow`, `Deny`, `Log` and `Pass` actions, and cluster-wide policies the platform team
  owns.
- **GKE Dataplane V2** is built on Cilium. It enforces standard NetworkPolicy, adds network
  policy logging to Cloud Logging, and offers FQDN-based network policies.
- **AdminNetworkPolicy** (the Kubernetes network-policy-api project) is the upstream attempt
  at cluster-scoped, ordered, admin-owned policy with deny. It is still alpha; check whether
  your plugin implements it before you plan around it.

Using a plugin's own resources buys features at the cost of portability; a platform team
usually keeps app teams on standard NetworkPolicy and uses the extended resources for
platform-wide guardrails.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l06-try
kubectl config set-context --current --namespace l06-try

kubectl create deployment server --image=nginx:1.27-alpine
kubectl expose deployment server --port 80
kubectl run client --image=busybox:1.36.1 --labels=role=client -- sleep 3600
kubectl run stranger --image=busybox:1.36.1 -- sleep 3600
kubectl wait --for=condition=Ready pod/client pod/stranger --timeout=60s
kubectl rollout status deploy/server
```

**1. Default allow.** Both clients reach the server.

```bash
kubectl exec client -- wget -q -T 3 -O /dev/null http://server && echo client OK
kubectl exec stranger -- wget -q -T 3 -O /dev/null http://server && echo stranger OK
```

**2. Deny all ingress in the namespace.** Predict first: what will `client` see?

```bash
kubectl apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
spec:
  podSelector: {}
  policyTypes: [Ingress]
EOF
kubectl exec client -- wget -q -T 3 -O /dev/null http://server; echo "exit $?"
```

On k3s you get `Connection refused` immediately: kube-router rejects the connection.

**3. Allow only labelled clients, on port 80.**

```bash
kubectl apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: server-from-clients
spec:
  podSelector:
    matchLabels: {app: server}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector:
            matchLabels: {role: client}
      ports:
        - {protocol: TCP, port: 80}
EOF
kubectl exec client -- wget -q -T 3 -O /dev/null http://server && echo client OK
kubectl exec stranger -- wget -q -T 3 -O /dev/null http://server; echo "stranger exit $?"
kubectl describe networkpolicy server-from-clients
```

**4. Deny egress and watch DNS break.**

```bash
kubectl apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-egress
spec:
  podSelector: {}
  policyTypes: [Egress]
EOF
kubectl exec client -- nslookup server.l06-try.svc.cluster.local; echo "exit $?"
kubectl exec client -- wget -q -T 3 -O /dev/null http://server; echo "exit $?"
```

The second command fails with `bad address 'server'`: the name never resolved, so no
connection was even attempted. Nothing about the server changed.

**5. Allow DNS, and client to server.** The `allow-dns` policy from Concepts, plus an
egress allow for the client:

```bash
kubectl apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: kube-system}
          podSelector:
            matchLabels: {k8s-app: kube-dns}
      ports:
        - {protocol: UDP, port: 53}
        - {protocol: TCP, port: 53}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: client-to-server
spec:
  podSelector:
    matchLabels: {role: client}
  policyTypes: [Egress]
  egress:
    - to:
        - podSelector:
            matchLabels: {app: server}
      ports:
        - {protocol: TCP, port: 80}
EOF
kubectl exec client -- nslookup server.l06-try.svc.cluster.local
kubectl exec client -- wget -q -T 3 -O /dev/null http://server && echo client OK
kubectl get networkpolicy
```

Busybox's `nslookup` handles the search list poorly, so give it the full name. Your app's
resolver (or `wget`) uses the search list as usual.

**6. Look at the enforcement.** The policies became iptables rules on each node:

```bash
docker exec k3d-practice-agent-0 iptables-save | grep -E 'KUBE-NWPLCY|KUBE-POD-FW' | head
```

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l06-try
```

## Common mistakes

- **Default-deny egress without a DNS allow.** Every client error turns into a name
  resolution failure: `bad address`, `Name or service not known`, `getaddrinfo ENOTFOUND`,
  `no such host`. Check DNS before you check the app.
- **The AND/OR dash.** A separate `- podSelector` item next to a `- namespaceSelector` item
  opens far more than intended. `kubectl describe networkpolicy` spells out the result.
- **Policy on the Service port.** A rule for port 80 when the pod listens on 8080 behind the
  Service. Policy sees the pod port.
- **Assuming the policy is enforced.** On a plugin without NetworkPolicy support, it's
  accepted and does nothing. Test with a connection that should be denied, not only one that
  should be allowed.
- **Reading `Connection refused` as "nothing listening".** On kube-router that's also what a
  policy denial looks like. Check the endpoints and the policies before you blame the app.
- **Opening egress to `0.0.0.0/0` "for now".** It stays forever. If a workload needs an
  external API, allow that range or use your plugin's FQDN rules.
- **Selecting namespaces by a label nobody maintains.** `kubernetes.io/metadata.name` is set
  by the API server and can't drift; custom labels like `team: payments` can.

## AWS ↔ GCP

| | AWS (EKS) | GCP (GKE) |
|---|---|---|
| NetworkPolicy enforcement | the VPC CNI's built-in network policy agent (turned on in the add-on config), or Calico / Cilium | Dataplane V2 (Cilium-based), on by default for Autopilot; older clusters used Calico |
| Policy logging | VPC CNI policy logs on the node; Cilium/Hubble if you run it | network policy logging to Cloud Logging |
| Beyond NetworkPolicy | **security groups for pods** (an AWS security group on a pod's network interface, so cloud resources like RDS can allow "this workload") | FQDN network policies on Dataplane V2; VPC firewall rules can target node tags or service accounts |
| Outside the cluster | security groups and NACLs | VPC firewall rules and hierarchical firewall policies |

NetworkPolicy controls traffic between pods. Cloud firewalls control traffic between
machines and networks. You usually need both, and a connection must get past both.

## Check yourself

1. A namespace has one policy: it selects `app=db` and allows ingress from `app=api` on
   5432. Can `web` (no policy selects it) connect to `db`? Can `db` connect to the internet?
2. You apply `podSelector: {}` with `policyTypes: [Ingress, Egress]` and no rules. Then
   `web` can't reach `api` even though `api` has an ingress policy allowing `web`. Why?
3. Explain the difference between a `from` list containing one item with both a
   `namespaceSelector` and a `podSelector`, and one with two items.
4. After a default-deny rollout, every service logs `Name or service not known`. What
   happened and what is the fix?
5. How do you prove a cluster enforces NetworkPolicy at all?
6. Why is an `ipBlock` for a Service's ClusterIP usually the wrong way to allow traffic to it?

<details>
<summary>Answers</summary>

1. `web` → `db`: no. `db` is isolated for ingress and only `api` is allowed. `web` isn't
   isolated for egress, but the connection still needs `db`'s ingress to allow it. `db` →
   internet: yes. No policy selects `db` for egress, so its egress is open.
2. The default-deny isolates `web` for egress too. The connection needs `web`'s egress to
   allow `api` as well as `api`'s ingress to allow `web`. Add an egress allow on `web` (and a
   DNS allow).
3. One item: AND, the pods matching the pod selector inside the matching namespaces. Two
   items: OR, every pod in the matching namespaces, plus the matching pods in the policy's
   own namespace.
4. Egress is denied, including to the cluster DNS pods, so every lookup fails before any
   connection is made. Allow egress to the DNS pods (namespace `kube-system`,
   `k8s-app=kube-dns`) on UDP and TCP 53.
5. Apply a policy that should block a specific connection, and show that connection failing
   while an allowed one still works. The existence of the objects proves nothing; you can
   also look for the plugin's rules on a node (iptables chains, Cilium's policy list).
6. Policy is evaluated on the real pod addresses, after the Service's virtual IP has been
   translated to a pod IP, so a rule for the ClusterIP matches nothing (behaviour varies by
   plugin). Select the backend pods with a `podSelector` and their target port instead.

</details>

## The challenge

[challenge/README.md](challenge/README.md): lock down a three-tier app to an exact
allow-list, with metrics scraping from another namespace and DNS for everyone. The grader
runs a connectivity matrix from inside every pod.

## Further reading

- *Networking and Kubernetes* (Strong & Lancey), ch. 4 "Kubernetes Networking Introduction"
  (NetworkPolicy and CNI enforcement) and ch. 5 "Kubernetes Networking Abstractions".
- *Core Kubernetes* (Vyas & Love), ch. 6 "Troubleshooting large-scale network errors"
  (how plugins enforce policy, and debugging drops).
- Network policies: <https://kubernetes.io/docs/concepts/services-networking/network-policies/>
- Declare network policy (walkthrough):
  <https://kubernetes.io/docs/tasks/administer-cluster/declare-network-policy/>
- k3s networking (kube-router policy controller, `--disable-network-policy`):
  <https://docs.k3s.io/networking/basic-network-options>
- Network Policy API (AdminNetworkPolicy): <https://network-policy-api.sigs.k8s.io/>
- Cilium network policy: <https://docs.cilium.io/en/stable/security/policy/>
- Calico policy: <https://docs.tigera.io/calico/latest/network-policy/>
- GKE network policy and Dataplane V2:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/network-policy> and
  <https://cloud.google.com/kubernetes-engine/docs/concepts/dataplane-v2>
- EKS network policies with the VPC CNI:
  <https://docs.aws.amazon.com/eks/latest/userguide/cni-network-policy.html>
- EKS security groups for pods:
  <https://docs.aws.amazon.com/eks/latest/userguide/security-groups-for-pods.html>
