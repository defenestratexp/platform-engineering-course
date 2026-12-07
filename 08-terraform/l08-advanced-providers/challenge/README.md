# l08 challenge: three regions, one global zone

**Type:** build-to-a-contract. **Time:** 45-75 minutes. **Needs:** Terraform 1.9+, jq, and
network access to the Terraform registry for `hashicorp/random` and `hashicorp/local`. No
cloud account: `random` and `local` resources stand in for clusters, buckets and DNS
records, and the provider configurations stand in for per-region `google` configurations.

## The ticket

> **PLAT-3301** · Regional stacks for europe-west1 and asia-southeast1
>
> The `regional-stack` module has only ever run in `us-east1`, from a root module that uses
> the default provider configuration for everything. We're launching in `europe-west1` and
> `asia-southeast1`. Each region's stack must be built with **that region's** provider
> configuration. Each stack's DNS record goes into the shared global zone, which is managed
> through a separate **global** configuration, never a regional one.
>
> Last time somebody tried this with one module block and `for_each`, every region's stack
> ended up in us-east1. The review will check the plan JSON, not the code.

## What you have

```
work/
  main.tf                        root module: one stack, default provider configuration
  modules/regional-stack/main.tf the module; read its header comment
```

## Done when

In `work/`:

- The root module configures `random` with four aliased configurations named
  `us_east1`, `europe_west1`, `asia_southeast1` and `global`. (With the google provider each
  would set its region; `random` has no settings, so here only the names differ.)
- There are three module calls of `./modules/regional-stack`, named `us_east1`,
  `europe_west1` and `asia_southeast1`, each with its `region` (`us-east1`, `europe-west1`,
  `asia-southeast1`).
- In each stack, the regional resources (`random_pet.cluster`, `random_id.bucket`) use that
  region's configuration and `random_id.dns_record` uses `global`, as recorded in the plan
  JSON's `provider_config_key`.
- No resource uses the default (unaliased) `random` configuration.
- A root output `stacks` is a map keyed by region name; each value has that stack's
  `cluster_name`, `bucket_name` and `dns_name`.
- `terraform apply` writes `out/<region>.json` for each region, matching `stacks`.
- `./verify.sh` prints PASS. It plans and applies a clean copy of `work/` and reads the
  plan JSON.

## Rules

- Change `work/main.tf` and `work/modules/regional-stack/main.tf` as you need; the module's
  resources keep their names.
- Check your own wiring before running `verify.sh`: `terraform plan -out`, then
  `terraform show -json` and jq.
- Don't edit `verify.sh` or anything under `starter/`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```
