# l04 Hardening clusters and workloads

By the end you can read a CIS Kubernetes Benchmark item and say whether it is yours or the
cloud provider's, describe what a private GKE cluster and a hardened node image change,
and make real workloads run under the Pod Security `restricted` profile with read-only root
filesystems, no capabilities, seccomp, no stray ServiceAccount tokens and a default-deny
network, without breaking them.

## Why it matters on a platform team

Most container escapes and lateral movement start from defaults: a pod running as root with
a writable filesystem, a token that can talk to the API server mounted in a pod that never
needed it, a flat network where every pod reaches every other. The platform team sets those
defaults for hundreds of services at once, through namespace labels, admission policy,
templates and node configuration. Hardening done well is invisible to tenants; done badly it
is a wave of `CrashLoopBackOff` and a rollback. In compliance terms this lesson is CM-6
(configuration settings), CM-7 (least functionality), AC-6 (least privilege), SC-7
(boundary protection) and AU-2/AU-12 (audit logging), and the CIS benchmark is the usual
yardstick an assessor brings.

## Concepts

### The CIS Kubernetes Benchmark, and who it applies to

The **CIS Kubernetes Benchmark** is a numbered list of hardening recommendations, each with
an audit command and a remediation: API server flags (anonymous auth off, audit logging on,
admission plugins), etcd (TLS, encryption), kubelet settings (no anonymous access,
authorization mode `Webhook`, read-only port off), file permissions on nodes, and a
**policies** section (RBAC, Pod Security, network policy, secrets). Items are **Level 1**
(sensible everywhere) or **Level 2** (defence in depth, may cost something), and
**Automated** (checkable by a tool) or **Manual**.

On a managed cluster you can't touch the control plane, so CIS publishes separate
benchmarks: the **CIS GKE Benchmark** and **CIS EKS Benchmark**. Google and AWS state which
items they meet for you (control plane, etcd, most kubelet settings) and which are yours
(node pool configuration, RBAC, workloads, network policy). That split is the shared
responsibility model again (l01): read the provider's list before you write a POA&M entry
for an API server flag you can't change.

Tools: `kube-bench` runs the node and control-plane checks on a node (useful on self-managed
clusters and for the node parts on managed ones); Kubescape and Trivy (`trivy k8s`) scan
workloads and cluster configuration against CIS and the NSA/CISA hardening guidance. GKE's
security posture dashboard reports workload configuration issues across a fleet.

### The control plane: private clusters and authorised networks

The API server is the most valuable target in the cluster. On GKE:

- **Private nodes**: nodes get internal IPs only. Egress to the internet, if any, goes
  through Cloud NAT, and Google APIs through Private Google Access.
- **Private endpoint**: the control plane is reachable only on an internal address in your
  VPC (or via DNS-based endpoint access controlled by IAM). Admins reach it from an approved
  subnet, through Identity-Aware Proxy, or via Connect Gateway, not from the internet.
- **Authorised networks**: an allowlist of source ranges for the control plane, the
  backstop if an endpoint is public.
- **Workload Identity**, and the GKE metadata server on every node, so pods can't read the
  node's credentials from the metadata service
  ([09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/)).

The EKS equivalents are a private endpoint (`endpointPublicAccess=false`), public access
CIDR restrictions, private subnets with VPC endpoints for AWS APIs, and IMDSv2 with a hop
limit of 1 so pods can't reach the node's instance role.

A webhook or a network policy that has to reach the API server, or that the API server has
to reach, needs explicit firewall rules on a private cluster; that is the most common
"works on dev, broken on prod" difference.

### Nodes: small, immutable, measured

- **Container-Optimized OS (COS)** on GKE and **Bottlerocket** on EKS are minimal,
  container-only operating systems: read-only root filesystem, no package manager, atomic
  updates, and far less to patch than a general-purpose distribution. You don't SSH in and
  change them; you replace them.
- **Shielded GKE Nodes**: secure boot (only signed bootloaders and kernels), measured boot
  with integrity monitoring (a virtual TPM records what booted), and node identity that
  stops a stolen node credential from impersonating another node. **Confidential GKE
  Nodes** add memory encryption for workloads that need it.
- **Auto-upgrade and release channels** keep nodes patched; surge upgrades and PDBs keep it
  safe ([07/l05](../../07-kubernetes-production/l05-day2-operations/)).
- **GKE Sandbox (gVisor)** runs untrusted pods with a user-space kernel, selected per pod
  with a `RuntimeClass`: a stronger boundary when tenants run code you don't trust.

### Pod Security: the restricted profile, field by field

Pod Security Admission and its three levels were introduced in
[07/l02](../../07-kubernetes-production/l02-admission-and-policy/). Here is what
`restricted` actually requires, and what each setting protects against:

| Setting | Required by `restricted` | What it stops |
|---|---|---|
| `runAsNonRoot: true` | yes | root in the container is root on the node if anything else fails |
| `allowPrivilegeEscalation: false` | yes | setuid binaries and `no_new_privs`-bypassing tricks gaining privileges |
| `capabilities.drop: ["ALL"]` (only `NET_BIND_SERVICE` may be added back) | yes | the default capability set (`CHOWN`, `NET_RAW`, `SETUID`...) used for spoofing and escalation |
| `seccompProfile.type: RuntimeDefault` (or `Localhost`) | yes | hundreds of rarely needed syscalls, a large share of kernel exploits |
| no `privileged`, no host namespaces, no `hostPath`, no host ports | yes (already in `baseline`) | direct access to the node |
| only `configMap`, `secret`, `emptyDir`, `projected`, `downwardAPI`, `csi`, `persistentVolumeClaim`, `ephemeral` volumes | yes | volume types that reach the node |
| `readOnlyRootFilesystem: true` | **no**, but on every serious checklist (CIS, NSA/CISA, Trivy `KSV-0014`) | an attacker writing tools or modifying binaries inside the container |
| `automountServiceAccountToken: false` where the API isn't used | **no** | a stolen token from a pod that never needed one |

Two traps when you turn these on:

- **`runAsNonRoot` needs a numeric user.** The kubelet checks the image's `USER`. If the
  image runs as root (busybox, most base images) the pod fails with
  `container has runAsNonRoot and image will run as root`. If the image's `USER` is a
  **name** (`curl_user`, `nginx`), the kubelet can't prove it isn't root and fails with
  `image has non-numeric user (...), cannot verify user is non-root`. Set `runAsUser` (and
  `runAsGroup`) to a number in the pod or container `securityContext`.
- **A read-only root filesystem breaks every write the app does.** Find them (`/tmp`, caches,
  PID files, log files, `nginx` client body paths) and mount an `emptyDir` exactly there,
  with a `sizeLimit`. Running the container once with `readOnlyRootFilesystem: true` and
  reading the error is the fastest way to find them.

**Seccomp and AppArmor.** Seccomp filters system calls; `RuntimeDefault` is the container
runtime's curated profile and is the right default. A `Localhost` profile is a custom one
installed on the node, for workloads that need to be locked down further (or that need one
blocked syscall). AppArmor (and SELinux on some distributions) restricts file and
capability access by path; COS ships an AppArmor default profile, and since Kubernetes 1.30
it is set with `securityContext.appArmorProfile` rather than an annotation.

**Enforce, warn, audit.** PSA's `enforce` rejects pods. The pods, not the Deployment: a
Deployment that violates the profile is accepted, and its ReplicaSet then fails to create
pods with `FailedCreate` events, which is easy to miss. `warn` shows a warning at
`kubectl apply` time for workloads too, and `audit` records violations in the audit log.
Roll out with `warn` and `audit` first, fix what they report, then `enforce`.

### ServiceAccount tokens: mount them only where they are used

Every pod gets a ServiceAccount, and by default a projected, short-lived token for it at
`/var/run/secrets/kubernetes.io/serviceaccount/token`. Most application pods never call the
Kubernetes API, so that token is only useful to an attacker. Turn it off with
`automountServiceAccountToken: false` on the pod spec (or on the ServiceAccount, with pods
opting back in). Pods that do call the API get their **own** ServiceAccount with a Role
scoped to exactly what they need, as [07/l01](../../07-kubernetes-production/l01-multi-tenancy-and-rbac/)
covered. On GKE the same token is what Workload Identity exchanges for Google credentials,
so the same rule protects cloud access too.

### The network: default deny, then the flows you can name

Network policy mechanics are in [06/l06](../../06-kubernetes-networking/l06-network-policy/).
The hardening rule is simple to say: every tenant namespace starts with a policy that
selects every pod and allows nothing, in both directions, and then one policy per real flow.
Three flows always need thought:

- **DNS.** With egress denied, nothing resolves. Allow UDP and TCP 53 to the cluster DNS
  pods (`k8s-app: kube-dns` in `kube-system` on most clusters).
- **Ingress from the gateway.** Allow the gateway's pods (by namespace and pod labels) to
  the backend's **container port**. Policies see the pod's port after the Service has
  translated the address, not the Service port.
- **The Kubernetes API server.** It isn't a pod in your cluster, so pod and namespace
  selectors can't match it. Allow it with an `ipBlock` for the API server's endpoint
  addresses and port (look at the `kubernetes` Service's EndpointSlice in `default`), which
  is again the post-translation address. On GKE that is the control plane's private
  endpoint address; Cilium-based dataplanes (GKE Dataplane V2) and their own policy types
  can also match the API server by entity.

Network policy is enforced by the network plugin, not by Kubernetes itself. On GKE enable
Dataplane V2 (or network policy enforcement); k3s enforces it with its built-in controller.
A policy applied to a cluster that doesn't enforce it does nothing, silently.

### Audit logging

The API server's **audit log** records who did what: every request, at a level chosen by
an **audit policy** (`None`, `Metadata`, `Request`, `RequestResponse`) per resource and verb.
Secrets should be logged at `Metadata` only, so the log doesn't become a store of secret
values. On GKE, Kubernetes API audit entries go to Cloud Audit Logs (Admin Activity always
on, Data Access configurable) next to every Google Cloud API call, which is what AU-2 and
AU-12 ask for; route them to a locked bucket in a separate project for AU-9 (l01). On EKS,
enable the control plane's `audit` log type to CloudWatch Logs. Pod Security's `audit` mode
writes its findings into the same log as annotations.

## Try it

You need the k3d `practice` cluster and `kubectl`. This takes about ten minutes.

```bash
kubectl create namespace m11-l04-try
kubectl label namespace m11-l04-try pod-security.kubernetes.io/enforce=restricted

# 1. A plain pod is rejected, with the list of what restricted wants.
kubectl -n m11-l04-try run plain --image=busybox:1.36.1 --restart=Never -- sleep 3600

# 2. Meet the four requirements, and the image's root user bites.
cat <<'EOF' > demo.yaml
apiVersion: v1
kind: Pod
metadata:
  name: hardened
  namespace: m11-l04-try
spec:
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    seccompProfile: {type: RuntimeDefault}
  containers:
  - name: c
    image: busybox:1.36.1
    command: ["sh", "-c", "echo started > /tmp/started && sleep 3600"]
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities: {drop: ["ALL"]}
EOF
kubectl apply -f demo.yaml
kubectl -n m11-l04-try get pod hardened      # CreateContainerConfigError
kubectl -n m11-l04-try describe pod hardened | grep -i 'runAsNonRoot'
```

The pod is admitted (the spec is compliant) but the kubelet refuses to start it: busybox
runs as root. Add `runAsUser: 65534` under the pod's `securityContext`, delete and
re-apply. Now it starts and immediately crashes:

```bash
kubectl -n m11-l04-try delete pod hardened
# edit demo.yaml: add runAsUser: 65534
kubectl apply -f demo.yaml
kubectl -n m11-l04-try logs hardened         # sh: can't create /tmp/started: Read-only file system
```

Mount an `emptyDir` at `/tmp` (a `volumes:` entry and a `volumeMounts:` entry), re-create
it, and check what an attacker inside it would find:

```bash
kubectl -n m11-l04-try exec hardened -- id                          # uid=65534
kubectl -n m11-l04-try exec hardened -- touch /bin/evil             # Read-only file system
kubectl -n m11-l04-try exec hardened -- ls /var/run/secrets 2>&1    # No such file or directory
kubectl -n m11-l04-try exec hardened -- grep -E 'Cap(Eff|Bnd)|Seccomp:' /proc/self/status
kubectl delete namespace m11-l04-try
```

`CapEff` and `CapBnd` are all zeros, and `Seccomp: 2` means a filter is active.

## Common mistakes

- **Relabelling the namespace to `baseline` to make the errors stop.** The namespace label is
  the control; the workloads are what need fixing.
- **Looking at the Deployment instead of the ReplicaSet.** `kubectl get deploy` shows 0/1 and
  nothing else; `kubectl get events` or `kubectl describe rs` shows the PSA rejection.
- **`runAsNonRoot` without a numeric `runAsUser`** for images whose user is root or a name.
- **`readOnlyRootFilesystem` without finding the writes.** CrashLoopBackOff with
  `Read-only file system` in the logs. Mount `emptyDir` volumes at the paths the app writes,
  not over the whole filesystem.
- **Replacing a `hostPath` with nothing.** If the app wrote logs there, it still needs to
  write them somewhere: an `emptyDir` (and stdout for collection) keeps it working.
- **Default deny without DNS.** Every connection fails by name, which looks like a DNS outage.
- **Allowing the Service port instead of the container port** in an ingress rule.
- **Trying to select the API server with a pod or namespace selector.** It needs an
  `ipBlock` for its endpoint address and port.
- **Turning off automount on the ServiceAccount the operator uses.** The pod that needs the
  API loses it; give API-using pods their own ServiceAccount and leave the opt-out on the
  rest.

## AWS ↔ GCP

| Need | GKE | EKS |
|---|---|---|
| Benchmark | CIS GKE Benchmark | CIS EKS Benchmark |
| Private control plane | private endpoint or DNS-based endpoint, authorised networks | private endpoint, public access CIDRs |
| Hardened node OS | Container-Optimized OS, Shielded GKE Nodes, Confidential Nodes | Bottlerocket, EKS optimised AMIs; Nitro-based isolation |
| Pod access to node credentials | blocked by the GKE metadata server with Workload Identity | IMDSv2 with hop limit 1, Pod Identity or IRSA |
| Sandboxed pods | GKE Sandbox (gVisor) | Fargate (one pod per microVM) |
| Network policy enforcement | Dataplane V2 (Cilium) or Calico | VPC CNI network policy support, or Calico/Cilium |
| Audit logs | Cloud Audit Logs | control plane `audit` logs to CloudWatch Logs |
| Posture scanning | GKE security posture dashboard, Security Command Center | Amazon Inspector, GuardDuty EKS protection, Security Hub |

## Check yourself

1. Which of these does Pod Security `restricted` require: `readOnlyRootFilesystem`,
   `runAsNonRoot`, `automountServiceAccountToken: false`, seccomp `RuntimeDefault`?
2. A pod has `runAsNonRoot: true` and the image's `USER` is `app`. It fails to start. Why,
   and what fixes it?
3. You applied a default-deny policy and every pod in the namespace now logs "bad address".
   What did you forget?
4. Why can't a NetworkPolicy allow traffic to the API server with a `namespaceSelector` for
   `default`?
5. A CIS GKE Benchmark item says the API server must have audit logging enabled. Whose item is
   it, and what evidence would you give?
6. What do shielded nodes protect against that Pod Security doesn't?

<details>
<summary>Answers</summary>

1. `runAsNonRoot` and seccomp (`RuntimeDefault` or `Localhost`) are required.
   `readOnlyRootFilesystem` and turning off token automount are not, but they belong in any
   hardening baseline.
2. The kubelet can't verify that a named user isn't root, so it refuses to start the
   container. Set a numeric `runAsUser` (and `runAsGroup`).
3. DNS: egress to the cluster DNS pods on UDP and TCP 53.
4. The API server isn't a pod; the `kubernetes` Service's endpoints are the control plane's
   addresses. Policy sees the translated destination, so it needs an `ipBlock` for those
   addresses and the endpoint port.
5. Mostly Google's: GKE runs the API server and its audit logging, and the benchmark marks it
   as provider-managed. Your part is the Cloud Audit Logs configuration (Data Access logs,
   retention, sink), with the audit config and the log bucket settings as evidence.
6. Tampering with the node's boot chain (bootkits, rootkits in the kernel or bootloader) and
   node impersonation. Pod Security restricts what pods may do on a healthy node; shielded
   nodes help make sure the node is the one you think it is.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a namespace has just been switched to Pod
Security `restricted`, and none of its four workloads can start. Harden them so they run,
still do their jobs, carry no ServiceAccount token they don't need, and sit behind a
default-deny network that allows only the flows the app uses, including one to the
Kubernetes API server.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 12 "Multitenancy" (a
  restrictive pod security default, written for PodSecurityPolicy, now Pod Security
  Admission), ch. 5 "Pod Networking" and ch. 10 "Identity".
- *Accelerating DevSecOps on AWS* (Swaraj), ch. 5 "Securing Private EKS Cluster for
  Production" (private endpoints, image mirroring, IRSA, posture scanning with Kubescape,
  Gatekeeper).
- [CIS Kubernetes, GKE and EKS Benchmarks](https://www.cisecurity.org/benchmark/kubernetes);
  [GKE CIS benchmark compliance](https://cloud.google.com/kubernetes-engine/docs/concepts/cis-benchmarks);
  [kube-bench](https://github.com/aquasecurity/kube-bench).
- Kubernetes: [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/),
  [Security context](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/),
  [Seccomp](https://kubernetes.io/docs/tutorials/security/seccomp/),
  [AppArmor](https://kubernetes.io/docs/tutorials/security/apparmor/),
  [Service account tokens](https://kubernetes.io/docs/concepts/security/service-accounts/),
  [Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/).
- Google Cloud: [Hardening your cluster](https://cloud.google.com/kubernetes-engine/docs/how-to/hardening-your-cluster),
  [Private clusters and control plane access](https://cloud.google.com/kubernetes-engine/docs/concepts/network-isolation),
  [Shielded GKE Nodes](https://cloud.google.com/kubernetes-engine/docs/how-to/shielded-gke-nodes),
  [Container-Optimized OS](https://cloud.google.com/container-optimized-os/docs).
- AWS: [EKS Best Practices Guide, security](https://docs.aws.amazon.com/eks/latest/best-practices/security.html),
  [Bottlerocket](https://bottlerocket.dev/).
- NSA/CISA [Kubernetes Hardening Guidance](https://media.defense.gov/2022/Aug/29/2003066362/-1/-1/0/CTR_KUBERNETES_HARDENING_GUIDANCE_1.2_20220829.PDF);
  NIST [SP 800-190](https://csrc.nist.gov/pubs/sp/800/190/final).
