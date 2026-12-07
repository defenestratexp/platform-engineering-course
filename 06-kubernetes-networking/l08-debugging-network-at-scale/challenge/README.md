# m06-l08 challenge: "catalog unavailable"

**Type:** break/fix. **Time:** 30-60 minutes. **Needs:** k3d cluster `practice` (`kubectl`
context `k3d-practice`) with NetworkPolicy enforcement (k3s enforces it by default).
Everything lives in namespace `m06-l08`.

## The ticket

> **SHOP-1309** · Priority: high · Reported by: storefront on-call
>
> Since Friday's changes the storefront shows "catalog unavailable" on every page. Our logs
> just say `ERROR catalog unavailable`. The catalog team says their pods are all green and
> nothing is wrong on their side. Security also merged something on Friday, no idea if it's
> related. Can the platform team take a look? We need this back today.

## Setup

```bash
./setup.sh
```

`kubectl -n m06-l08 logs deploy/storefront -f` shows what the storefront sees.

## What's in the namespace

- `storefront`: calls `http://catalog/products` every 5 seconds and logs the outcome.
- `catalog`: the catalog API, behind Service `catalog`.
- `ledger`: the payments ledger, behind Service `ledger`.
- NetworkPolicy `storefront-egress`, from security review SEC-88: **storefront may only talk
  to catalog; ledger holds payment data and must never be reachable from storefront.**

## Done when

- From inside a storefront pod, `catalog` resolves and `http://catalog/products` returns the
  catalog's JSON, every time.
- Storefront still **cannot** connect to `ledger` (SEC-88 stands), and other pods can still
  reach `ledger` as before.
- `./verify.sh` prints PASS.

## Rules

- Work the path layer by layer and write each finding in `MY-NOTES.md` before you change
  anything: which layer, what you ran, what it showed. There is more than one fault.
- Use debug tooling (a throwaway netshoot pod, `kubectl debug` ephemeral containers) rather
  than changing the apps' images. Netshoot: `nicolaka/netshoot:v0.13`.
- Keep SEC-88 intact: fix what the policy is missing, don't delete or widen it beyond what
  storefront actually needs.
- Fixing live objects is fine. Bonus: also fix `manifests/shop.yaml` so a re-apply doesn't
  bring the faults back.

## Clean up

```bash
./teardown.sh
```
