# l03 challenge: ship storefront 1.4.0

**Type:** break/fix and publish. **Time:** 45-60 minutes. **Needs:** Helm 3.14+ or 4.x
(OCI support is built in from 3.8), Docker, `jq`, Python 3 with PyYAML. No cluster: this
one is about building and publishing the package. `setup.sh` runs a local OCI registry in a
container named `m23-l03-registry`, on `127.0.0.1` only.

## The ticket

> **SHOP-1204** · Priority: high
>
> Release storefront **2.7.1** with chart version **1.4.0**, published to the team registry
> under `charts/` (address in `.state/registry` after setup; it speaks plain HTTP). The chart
> in `charts/storefront` was last released as 1.3.0 by someone who has since moved teams.
> Things people have noticed since:
>
> - `helm dependency update` fails since the platform library was bumped.
> - The session cache runs out of memory: it was meant to get 64 MB and gets 16.
> - Staging turns the cache off with `cache.enabled=false`. It stays on.
> - Our air-gapped clusters pull through `mirror.example.com` by setting
>   `global.imageRegistry`. The cache honours it; the storefront image doesn't.
> - Nobody can remember why the storefront image tag doesn't follow the chart's
>   `appVersion`.

## Setup

```bash
./setup.sh
```

`charts/` holds three charts: `storefront` (the one you ship), `platform-lib` (the platform
team's library chart, 1.3.1) and `redis-lite` (the cache, used by storefront as `cache`).
Treat `platform-lib` and `redis-lite` as owned by other teams: don't change them.

## The contract

`helm pull oci://[registry]/charts/storefront --version 1.4.0` gives a chart that:

- has `appVersion` `2.7.1`, and by default runs image
  `registry.example.com/shop/storefront:2.7.1`; setting `image.tag` overrides the tag;
- includes the cache by default, with `--maxmemory 64mb`, and tells the storefront where it
  is (`CACHE_ADDR` = `[release]-cache:6379`);
- with `cache.enabled=false`, has no cache objects at all and no `CACHE_ADDR`;
- with `global.imageRegistry=mirror.example.com`, pulls every image from that registry;
- renders on its own, straight from the pulled archive: no `helm dependency` step for the
  consumer.

## Done when

`./verify.sh` prints PASS. It pulls 1.4.0 from the registry and renders the pulled archive
with the settings above. Your working copy in `charts/` doesn't count until it's published.

## Rules

- No AI assistance. `helm dependency`, `helm package`, `helm push`, `helm show`, and the
  Helm docs on dependencies, subchart values and OCI registries are what you need.
- Don't change `platform-lib` or `redis-lite`.
- Pushing 1.4.0 again replaces it in this registry, so you can retry. Write down in
  `MY-NOTES.md` why you shouldn't count on that in a real one.

## Clean up

```bash
./teardown.sh
```

It removes the registry container (and everything pushed to it) and `.state/`. It leaves
`charts/` alone.
