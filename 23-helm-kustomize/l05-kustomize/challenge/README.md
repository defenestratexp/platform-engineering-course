# l05 challenge: the overlays nobody trusts

**Type:** break/fix to a contract. **Time:** 45-60 minutes. **Needs:** k3d cluster
`practice` (`kubectl` context `k3d-practice`; `kubectl` 1.27+ for its built-in Kustomize
v5), `jq`, Python 3 with PyYAML. Namespaces `m23-l05-dev` and `m23-l05-prod`.

## The ticket

> **SHOP-1311** · Priority: high
>
> The `shop-api` deploy config (`app/`) is one base, an `hpa` component and three overlays.
> Since last week's "production hardening" PR:
>
> - `kubectl kustomize app/overlays/prod` doesn't build any more.
> - When it did build, the release review caught prod about to run the **dev** image
>   (`busybox:1.37`) instead of the pinned `1.36.1`.
> - Prod's `LOG_LEVEL` is still `info` and nobody knows where the `warn` went.
> - Staging autoscales and prod doesn't. It should be the other way round.
> - Every environment: when we change the page text, pods keep serving the old page until
>   someone restarts them.

## Setup

```bash
./setup.sh
```

It creates `m23-l05-dev` and `m23-l05-prod`. Build with `kubectl kustomize app/overlays/[env]`
and apply with `kubectl apply -k app/overlays/[env]` as often as you like.

## The contract

- All three overlays build with `kubectl kustomize`.
- **prod:** everything in `m23-l05-prod`; one container, `api`, image `busybox:1.36.1`,
  limits `cpu: 500m` and `memory: 128Mi`; env exactly `APP_MODE=standard` and
  `LOG_LEVEL=warn`; an HPA for the Deployment with `minReplicas: 3`.
- **dev:** image `busybox:1.37`, no HPA. **staging:** no HPA.
- In every overlay a change to the site content changes the pod template, so a normal
  `kubectl apply -k` rolls the pods.
- After `kubectl apply -k`, dev pods serve `hello from dev` and prod pods `hello from prod`.

## Done when

`./verify.sh` prints PASS. It builds all three overlays and checks the rendered objects,
then applies dev and prod and asks every pod for its page.

## Rules

- No AI assistance. `kubectl kustomize`, `kubectl explain`, and the Kustomize docs on
  `images`, `patches`, components and generators are what you need.
- Keep the shape: one base, the `hpa` component, three overlays. Fix things where they
  belong; don't copy the base into an overlay.
- No Helm here.

## Clean up

```bash
./teardown.sh
```
