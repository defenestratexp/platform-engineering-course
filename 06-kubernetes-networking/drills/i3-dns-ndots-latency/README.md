# DNS: every external call does three lookups

**Budget:** ~35m  ·  **Needs:** k3d `practice` cluster, kubectl
**Module:** [06 Kubernetes networking](../../README.md)  ·  **Lesson:** [f02](../../../00-fundamentals/f02-networking/)

## Symptom

From the platform team's weekly DNS review:

> The checkout service generates far more DNS traffic than anything else in the cluster, almost
> all of it NXDOMAIN. Its traces also show every call to the payment partner
> (`api.partner.example`) spending time in name resolution before the connection even starts.
> Checkout's traffic to the partner hasn't changed. Can someone find out why?

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-i3`:

- `checkout`: the service. It resolves the partner and the internal `ledger` service every two
  seconds and logs how it went.
- `dns-audit`: the platform's resolver for this namespace. It logs every question it receives
  (`kubectl -n drill-i3 logs deploy/dns-audit`) and passes it on to the cluster DNS. Platform
  rule: pod DNS goes through it. It is not the fault.

The manifests are in `manifests/`. Fix it however you would in real life (`kubectl edit`, or
edit the files and re-apply).

## Your job

Diagnose and fix it, then:

```bash
./verify.sh
```

Keep notes in `MY-NOTES.md` as you go. That file is reviewed for *reasoning* -
`verify.sh` only grades the fix.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can say exactly how many questions one partner lookup cost
before the fix, and why that number.

## Cleanup

```bash
./teardown.sh
```
