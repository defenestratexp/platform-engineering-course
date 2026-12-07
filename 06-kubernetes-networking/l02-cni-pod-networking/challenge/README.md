# l02 challenge: where does this pod's network live?

**Type:** build to a contract (an investigation tool). **Time:** 40-60 minutes.
**Needs:** k3d cluster `practice` with two nodes (`kubectl` context `k3d-practice`), Docker,
`jq`. Everything lives in namespace `m06-l02`.

## The ask

> **PLAT-733** · on-call tooling
>
> Half our "pod can't reach X" pages start with someone spending twenty minutes working out
> where the pod actually is on the network. We want a script that does that part in one
> command, so the on-call engineer can go straight to the interesting question.

## Setup

```bash
./setup.sh
```

This creates, in `m06-l02`:

- Deployment `spread`: four busybox pods spread across both nodes;
- Pod `quiet`: a container with no shell and no tools (you cannot `kubectl exec` into it);
- Pod `hostnet`: uses the node's own network namespace (`hostNetwork: true`).

The k3d nodes are Docker containers with the same names as the Kubernetes nodes, so
`docker exec k3d-practice-agent-0 <cmd>` runs a command on that node. The nodes have `ip`,
`crictl`, `iptables` and `nsenter`. (Their `bridge` command is the CNI bridge plugin, not the
iproute2 tool; use `ip` instead.)

## The contract

Write `work/inspect.sh` (executable). Usage:

```bash
work/inspect.sh POD [NAMESPACE]      # NAMESPACE defaults to m06-l02
```

It must print exactly these eight `key=value` lines (any order, nothing else needed):

| Key | Value |
|---|---|
| `node` | the node the pod runs on |
| `pod_ip` | the pod's IP address |
| `pod_cidr` | the pod CIDR assigned to that node |
| `host_veth` | the name of the node-side interface of the pod's veth pair, without any `@ifN` suffix; `none` if the pod uses the host network |
| `local_route_dev` | the device the pod's own node uses to send packets to `pod_ip` |
| `remote_node` | any other node in the cluster |
| `remote_route_dev` | the device `remote_node` uses to send packets to `pod_ip` |
| `remote_route_via` | the next-hop address `remote_node` uses for `pod_ip`, or `direct` if its route has no gateway |

"The device a node uses" means what the node's kernel would actually pick, not what you
expect it to pick.

Rules for the script:

- Use the kube context named in `$KUBE_CONTEXT` if it's set, otherwise `k3d-practice`.
- It may use `kubectl`, `docker exec` into the node containers, `jq` and standard tools.
- It must work for every pod above, including `quiet` and `hostnet`, and for pods it has
  never seen. Don't hard-code names, IPs or interfaces.
- Exit 0 on success, and finish within 60 seconds.

## Done when

`./verify.sh` prints PASS. It runs your script for every running pod in `m06-l02`, plus a
fresh pod it creates on a random node, with and without the namespace argument, and
compares each line with ground truth it gathers independently from the API server and from
the nodes' own kernels.

## Rules

- No AI assistance. Use `kubectl explain`, `crictl --help`, `man ip-route`, `man ip-link`,
  and what the nodes show you.
- Write each field's source in `MY-NOTES.md`, and why you trust it.
- Don't change the pods or the nodes. Read only.

## Clean up

```bash
./teardown.sh      # deletes the namespace; your work/ stays
```
