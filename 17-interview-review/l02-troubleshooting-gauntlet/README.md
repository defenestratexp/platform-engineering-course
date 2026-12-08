# l02 Troubleshooting gauntlet: many faults, one clock

By the end you can triage several broken workloads at once without thrashing: sweep the
cluster for everything unhealthy, sort the failures by the layer they come from, work the
cheapest ones first, prove each fix, and leave every guardrail you found in place.

## Why it matters on a platform team

Real incidents are rarely one clean fault. A change window, a node upgrade or a policy
rollout breaks five things in five namespaces, and the pages arrive in a random order. The
engineer who fixes the first page fastest is not the one who restores service fastest. The
one who does is the engineer who spends two minutes seeing *all* of it, recognises that three
of the failures share a cause, and doesn't make things worse by deleting the
NetworkPolicy that "was in the way".

## Concepts

### Breadth first, then depth

With one fault, depth-first works: start at the Pod, follow the evidence. With many, going
deep on the first thing you see is how you lose an hour. Do a **sweep** first:

```bash
kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded
kubectl get pods -A --no-headers | awk '{split($3, r, "/"); if (r[1] != r[2]) print}'    # not all Ready
kubectl get deploy -A --no-headers | awk '{split($3, r, "/"); if (r[1] != r[2]) print}'  # short of replicas
kubectl get events -A --field-selector=type=Warning --sort-by=.lastTimestamp | tail -40
kubectl get pvc -A | grep -v Bound
```

Two minutes of this gives you a list. Write it down. Then **classify** each item by the
first symptom, because the symptom tells you which layer to look at and which command
gives the evidence.

### The symptom tells you the layer

| What you see | Layer | First evidence |
|---|---|---|
| `Pending` | scheduling (requests, taints, selectors, affinity, volume) | `describe pod` → `FailedScheduling` lists the reason per node |
| no Pod at all, Deployment `0/N` | admission (quota, Pod Security, webhooks) | `describe rs` → `FailedCreate` |
| `ContainerCreating` for minutes | node: volumes, sandbox, CNI | `describe pod` events: `FailedMount`, `FailedAttachVolume`, `FailedCreatePodSandBox` |
| `ErrImagePull` / `ImagePullBackOff` | image name, tag, registry, pull Secret | `describe pod` → the pull error text |
| `CreateContainerConfigError` | a ConfigMap, Secret or key the spec references doesn't exist | `describe pod` → "couldn't find key ..." |
| `CrashLoopBackOff` | the process: config, OOM, probe kills | `describe pod` → Last State (exit code, reason), `logs --previous` |
| `Running`, `0/1` Ready | readiness: the app, or a dependency it checks | `describe pod` → `Readiness probe failed: ...`, then test the dependency by hand |
| Ready, but callers fail | Service, DNS, NetworkPolicy, RBAC on the caller | endpoints, `nslookup` from the caller, `auth can-i --as` |
| Everything Ready, an operation hangs | something guards it: a PDB, a finalizer, a lock | the operation's own error (`drain` says which PDB) |

Learn this table until you don't need it. In an interview, saying "Pending means the
scheduler rejected every node, so I read the `FailedScheduling` event, which names the
reason per node" is the whole answer to half the questions you'll get.

### Order the queue

With the list classified, choose the order on purpose:

1. **Shared causes first.** Three namespaces failing DNS at once is one problem (CoreDNS, or
   a cluster-wide policy), not three.
2. **Cheap and certain next.** An image typo or a wrong key name is a one-line fix you can
   confirm in seconds. Clearing them shrinks the noise.
3. **Then the ones that need thought**: policy, RBAC, scheduling.
4. **Time-box.** Fifteen minutes on one item without new evidence means you're stuck. Write
   down what you know and move on; fresh eyes on the second pass find it.

### Reading the evidence precisely

Most lost time comes from reading an error and fixing what you *expected* it to say. A few
habits help:

- **Quote the event.** `0/2 nodes are available: 1 node(s) didn't match Pod's node
  affinity/selector, 1 node(s) had untolerated taint {...}` names *two different reasons
  for two different nodes*. Fixing only the toleration leaves the Pod Pending if the
  selector is also wrong, and the reverse.
- **Compare names character by character.** Labels, keys, Secret names and StorageClass names
  are case-sensitive and typos are the commonest fault in real change windows. Put the two
  strings on adjacent lines (`kubectl get ... -o yaml | grep -n ...`) rather than trusting
  your eyes across two screens.
- **Test the dependency from the caller's seat.** A readiness probe that runs `wget` tells you
  *that* it fails, not *why*. `kubectl exec` into the caller and run the same command: a
  DNS error (`bad address`), a timeout (policy or routing) and `connection refused`
  (nothing listening) point at three different layers.
- **Ask the API what an identity can do**: `kubectl auth can-i list configmaps
  --as=system:serviceaccount:<ns>:<sa> -n <ns>`. A `403` in an app log is the API server
  telling you the exact verb and resource it denied.

### A real fix keeps the guardrail

Most guardrails exist because something went wrong once. A NetworkPolicy, a ResourceQuota, a
PodDisruptionBudget, a taint on a dedicated pool and a liveness probe each fail *closed*:
when they're misconfigured, the workload breaks. Deleting them makes the symptom go away
and silently re-opens the risk they were added for. The professional fix makes the
guardrail correct:

| Guardrail | Wrong fix | Real fix |
|---|---|---|
| egress NetworkPolicy blocks DNS | delete the policy | add an egress rule to the cluster DNS Pods on UDP and TCP 53 |
| ingress policy allows the wrong label | delete the default deny | fix the selector so exactly the intended client matches |
| quota rejects Pods without resources | delete the quota | give the Pods requests and limits (or add a LimitRange) |
| PDB allows zero disruptions | delete the PDB | `maxUnavailable: 1`, or `minAvailable` below the replica count |
| dedicated pool's taint keeps a Pod off | remove the taint | give the Pod the right toleration |
| liveness probe kills a healthy app | remove the probe | point it at an endpoint that reflects "wedged", and check its timings |
| Role too narrow | bind `cluster-admin` / `admin` | add exactly the verb and resource the app needs |

Interviewers probe exactly this: "you deleted the policy and it worked; what did you just
break?"

### Prove it, then write it down

A fix is done when you've **seen the symptom go away** (the Pod Ready, the call succeeding
from the caller) and **seen the guardrail still hold** (the intruder still blocked, `can-i`
still `no` for Secrets). Then write one line: symptom, evidence, cause, fix. That line is
your postmortem timeline, your hand-off note at the end of the shift, and your STAR story
in the next interview.

### Faults by class: what each looks like

- **DNS**: callers log `bad address` or `i/o timeout` on lookups; `nslookup` from the caller
  fails while the Service exists. Check the caller's `dnsPolicy` and resolv.conf, CoreDNS
  health, and any egress policy that selects the caller.
- **NetworkPolicy**: lookups work, connections time out. List the policies that select the
  source (egress) and the destination (ingress); compare their selectors to the real labels.
- **RBAC**: app logs a `403 ... cannot list resource "configmaps" ... in the namespace ...`.
  `auth can-i --as` confirms; read the Role's rules and the binding's subjects.
- **Probes**: liveness failing gives restarts with clean logs; readiness failing gives
  `Running 0/1`. `describe pod` shows the probe and the HTTP status or exec output.
- **OOM**: `Last State: Terminated, Reason: OOMKilled, Exit Code: 137`. Compare the limit
  with what the workload actually needs; a sawtooth climb means a leak, a fixed working set
  means the limit is just too small.
- **Image pull**: `ErrImagePull` then `ImagePullBackOff`; the event quotes the registry's
  answer (`not found`, `unauthorized`).
- **PVC binding**: Pod `Pending` with an unbound claim; `describe pvc` names the problem
  (no such StorageClass, no matching PV, waiting for first consumer).
- **Service selector**: endpoints empty while Pods are Ready; `get pods -l <selector>`
  returns nothing.
- **ConfigMap or Secret key**: `CreateContainerConfigError`, "couldn't find key X in
  ConfigMap ns/name".
- **PDB**: nothing is broken until someone drains: `Cannot evict pod as it would violate the
  pod's disruption budget`. `get pdb` shows `ALLOWED DISRUPTIONS 0`.
- **Taints and tolerations**: `Pending`, `untolerated taint {key: value}` in the event. Compare
  the toleration's key, value, operator and effect with the taint.
- **Requests too large**: `Pending`, `Insufficient memory` (or cpu) on every node, while
  usage graphs look idle.
- **Quota**: no Pods, the ReplicaSet's `FailedCreate` says "exceeded quota" or "must specify
  limits.memory".

## Try it

The challenge is the try-it. Before you start it, practise the sweep on the healthy cluster
so the commands are in your fingers:

```bash
kubectl --context k3d-practice get pods -A -o wide
kubectl --context k3d-practice get events -A --field-selector=type=Warning --sort-by=.lastTimestamp | tail
kubectl --context k3d-practice auth can-i --list --as=system:serviceaccount:default:default -n default | head
kubectl --context k3d-practice get pdb,resourcequota,networkpolicy -A
```

Expect: all Pods `Running` and Ready, few or no recent warnings, the default ServiceAccount
able to do almost nothing, and whatever guardrails other lessons left behind.

Then run the gauntlet: `cd challenge && ./setup.sh`, and start a timer of your own too.

## Common mistakes

- **Fixing the first thing you see.** Sweep first. The first page is rarely the root.
- **Changing two things at once.** If it works you don't know which change fixed it, and the
  other one may be a new fault.
- **Deleting and recreating to "reset".** It throws away the evidence (events, last state,
  restart counts) and rarely fixes a spec problem, which comes straight back.
- **Trusting `Running`.** `Running` is a phase; `0/1` Ready and a restart count tell the
  truth.
- **Patching the Pod instead of its owner.** The ReplicaSet replaces your edited Pod with
  the broken template. Fix the Deployment, the Role, the policy.
- **Forgetting immutable fields.** A PVC's StorageClass and a Deployment's selector can't be
  changed in place; you recreate the object (and know what that costs).

## Check yourself

1. Four apps in four namespaces show lookup timeouts at the same moment. What do you check
   before opening any of their namespaces?
2. A Pod is Pending with `1 node(s) had untolerated taint, 1 node(s) didn't match Pod's node
   affinity/selector`. You fix the toleration and it's still Pending. Why?
3. A Deployment shows `0/2` and there are no Pods at all. Where's the error, and what are the
   two most likely causes?
4. `relay` can't reach `origin` after an egress policy was added. Someone suggests deleting
   the policy. What's the better fix, and how do you prove the policy still works after?
5. A drain hangs on a two-replica Deployment. What do you look at, and what are two correct
   fixes?

<details>
<summary>Answers</summary>

1. Something shared: CoreDNS Pods and their logs in `kube-system`, the `kube-dns` Service and
   its endpoints, and any cluster-wide policy or recent change that touches DNS. Four
   simultaneous identical failures are one cause until proven otherwise.
2. The event named two reasons for two different nodes. The tolerated node may still not
   match the Pod's selector or affinity; both conditions have to hold on the same node.
3. On the ReplicaSet (`kubectl describe rs`), as `FailedCreate`: the Pods were rejected at
   admission. Most often a ResourceQuota (exceeded, or Pods missing the requests/limits it
   requires) or Pod Security Admission.
4. Add an egress rule to the cluster DNS Pods on UDP and TCP 53 (the policy forgot name
   resolution). Then prove `relay` reaches `origin`, and that a call from `relay` to
   something not allowed still times out.
5. `kubectl get pdb` (ALLOWED DISRUPTIONS) and the drain's own error naming the PDB. Fix with
   `maxUnavailable: 1`, or `minAvailable: 1`, or more replicas than `minAvailable`; never
   by deleting the PDB.

</details>

## Further reading

- *Cracking the Kubernetes Interview* (Vedmich, Dovnar): ch 16 (troubleshooting scenarios:
  Pending, image pulls, crash loops, probes, Services, DNS, NetworkPolicy, OOM and
  throttling, HPAs), ch 17 (the troubleshooting answer pattern, stuck rollouts, flapping
  nodes, STAR stories from incidents), ch 3 (probes, Pod phases vs container reasons).
- Kubernetes docs: [Debug Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-pods/),
  [Debug Services](https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/),
  [Debugging DNS resolution](https://kubernetes.io/docs/tasks/administer-cluster/dns-debugging-resolution/),
  [Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/),
  [Resource quotas](https://kubernetes.io/docs/concepts/policy/resource-quotas/),
  [Specifying a disruption budget](https://kubernetes.io/docs/tasks/run-application/configure-pdb/).
- Course lessons: [00/f10](../../00-fundamentals/f10-troubleshooting-method/) (the method),
  [06/l08](../../06-kubernetes-networking/l08-debugging-network-at-scale/),
  [12/l04](../../12-observability/l04-incident-response/).
