# l04 challenge: orders can't find anything

**Type:** break/fix. **Time:** 30-50 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), `jq`. Everything lives in namespace `m06-l04`.

## Setup

```bash
./setup.sh
```

In `m06-l04`:

- `ns-dns`: the namespace's resolver, a small CoreDNS. It logs every question it receives
  (`kubectl -n m06-l04 logs deploy/ns-dns`, one line per question: client, type, name,
  answer code), answers for the payment partner's zone, and passes everything else to the
  cluster DNS. **Platform rule: every pod in this namespace resolves through ns-dns, and only
  ns-dns.** It belongs to the platform team and is not the fault.
- `inventory`: a StatefulSet. Replica 0 is the primary.
- `orders`: before each request it resolves the partner (`api.partner.example`) and the
  inventory primary by its stable per-pod name, then logs what it got
  (`kubectl -n m06-l04 logs deploy/orders`).

The manifests, rendered with this cluster's addresses, are in `work/`. Fix it however you
would in real life: `kubectl edit`, or edit `work/*.yaml` and re-apply.

## The ticket

> **ORD-418** · Priority: high
>
> orders went live in its new namespace this morning and every request fails at name
> resolution, for both the partner and inventory. The platform team says ns-dns is healthy and
> that orders "isn't even asking them most of the time". They also want to know why, back on
> the old cluster, orders was the noisiest DNS client they had, mostly NXDOMAIN.
>
> orders must keep talking to the inventory **primary**, by name, never to "any inventory pod".

## Done when

`./verify.sh` prints PASS. Over a short window it checks that:

- the ns-dns Corefile and Deployment are as setup left them;
- every orders request resolves both names with no failures, the partner to its published
  address and inventory to the address of pod `inventory-0`;
- every DNS question orders sends arrives at ns-dns, and **each lookup costs exactly one
  question**: an `A` query for the partner's name or for `inventory-0`'s per-pod name, answered
  `NOERROR`. No search-list misses, no NXDOMAIN, nothing else.

## Rules

- No AI assistance. Use `kubectl exec ... cat /etc/resolv.conf`, the ns-dns log,
  `kubectl explain pod.spec.dnsConfig`, `kubectl explain statefulset.spec.serviceName`,
  `man 5 resolv.conf`, and a debug pod with `dig`.
- Before changing anything, write in `MY-NOTES.md` how many questions one partner lookup costs
  today and why, from the ns-dns log.
- Don't change ns-dns, CoreDNS in `kube-system`, or the orders code.

## Clean up

```bash
./teardown.sh
```
