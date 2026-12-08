# l04 challenge: you have the pager

**Type:** break/fix incident simulation on k3d, plus a written postmortem. **Time:** 60-90
minutes (aim to restore service within 15 minutes of starting).

## Setup

```bash
./setup.sh        # about a minute: deploys the shop, then the pipeline ships a release
```

It creates namespace `m12-l04` on the `practice` cluster and writes three files to
`work/` (git-ignored): `incident.log` (what happened before you were paged, with UTC
times), `release.yaml` (the manifest the deploy pipeline applied) and `postmortem.md` (a
template). Start a timeline of your own the moment you finish reading the page.

## The page

```
[FIRING:1] OrdersAvailabilitySLOBurn
  severity:  page
  service:   orders
  namespace: m12-l04
  summary:   orders is failing nearly 100% of requests; error budget burn rate > 14.4
             over both the 1h and 5m windows
  runbook:   see "Runbook" below
```

A message from the product manager, two minutes later:

> Today's release has the sales-tax change finance needs for this evening's close. Whatever
> you do, it has to be live today.

## Runbook: orders availability

- The service: `orders` (Deployment and Service `orders`, port 80) calls `pricing`
  (Deployment and Service `pricing`, port 8080) for every request.
- Check the symptom from inside the cluster:
  `kubectl get --raw "/api/v1/namespaces/m12-l04/services/http:orders:http/proxy/orders?item=widget"`
- Mitigate first. Find the cause after users are served again.
- The namespace's `guardrails` LimitRange is policy: containers may not ask for more than
  128Mi of memory. Don't change it.

## Done when

1. Customers are served by the **new** release: `GET /orders` returns 200 with the tax
   fields, from `orders` running the code in ConfigMap `orders-v2`.
2. It stays that way: for a full minute every request succeeds and no container restarts.
3. `work/postmortem.md` is written: blameless, with every placeholder replaced and the
   required sections filled in (see the template).

```bash
./verify.sh       # exit 0 = PASS (takes about 70 seconds: it watches for a minute)
./teardown.sh     # deletes the namespace; your work/ stays
```

`verify.sh` checks that the guardrail and the application code (the three ConfigMaps) are
unchanged, that both Deployments are fully rolled out, that `orders` answers with the new
release and a running `pricing` pod priced the order, then sends a request every 3 seconds
for 60 seconds while watching container restarts. Finally it reads `work/postmortem.md`:
Summary, Impact (quantified), Timeline (at least 5 timed entries), Contributing factors (at
least 2) and Action items (at least 2, each with an owner). It can't judge the quality of
your reasoning; that is what the postmortem is for.

## Rules

- No AI assistance. `kubectl explain`, `--help`, the tutorial and the Kubernetes docs.
- Mitigate before you diagnose, and write down the time of every action as you take it.
- One change at a time; say what you expect before each one.
- Scaling a broken Deployment up is not a fix. Neither is changing the application code,
  the LimitRange, `verify.sh` or anything in `manifests/`.
- Your fix forward goes in `work/release.yaml` (the source of truth for this release) and is
  applied from there.
