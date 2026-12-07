# f07 challenge: the web tier never came up

**Type:** break/fix. **Time:** 20-40 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`). Everything lives in namespace `f07`.

## The ticket

> **WEB-311** · Priority: high
>
> We moved the `web` app into its own namespace `f07` this morning and applied the
> manifests (`manifests/web.yaml` is exactly what we applied). `kubectl apply` said
> everything was created, no errors. But nothing answers on the `web` Service, and the
> dashboard says the Deployment has 0 of 2 ready. The platform team added a quota to the
> namespace last week; that's required policy and has to stay as it is.

## Setup

```bash
./setup.sh
```

## Done when

- Deployment `web` in `f07` runs at least 2 replicas and is fully rolled out.
- A request to Service `web` returns the page from the `web-content` ConfigMap.
- ResourceQuota `f07-quota` still exists, unchanged.
- `./verify.sh` prints PASS.

## Rules

- Work from what the cluster tells you (`get`, `describe`, events) before you read the
  manifest. Write down which component made each decision you find.
- Change the app, not the policy. Don't delete or loosen the quota.
- Fixing the live objects is fine, so is fixing `manifests/web.yaml` and re-applying it.
  Bonus: do both, so the next apply doesn't put the fault back.

## Clean up

```bash
./teardown.sh
```
