# l03 challenge: the credential sweep

**Type:** break/fix. **Time:** 45-60 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), `jq`, `base64`, `openssl` (or any way to make a random
string). Namespace `m07-l03`.

## The ticket

> **SEC-719** · Priority: critical
>
> The log pipeline's secret scanner fired on the shop namespace: the payment API key showed
> up in the checkout service's start-up logs, which go to a log index half the company can
> search. While we were looking, the reviewer found the orders database password committed
> to the shop repo ("it's base64, so it's encrypted"), and a pentest note from last year
> about every pod in the namespace being able to read Secrets through the API.
>
> Treat both credentials as compromised. Do a proper sweep: every place a credential can
> leak, not just the one the scanner found. The shop has to keep running.

## Setup

```bash
./setup.sh
```

The shop is three Deployments in `m07-l03`: `checkout`, `frontend` and `orders`. Its repo
is `work/manifests/` (setup copies it there and applies it). Treat that directory as Git:
whatever is in it is readable by everyone with repo access, forever.

## Done when

- Both credentials have **new** values, at least 16 characters, held in Kubernetes Secrets:
  `checkout-api` (key `api-key`) and `orders-db` (keys `username`, `password`).
- `checkout` reads the API key from the file `/etc/checkout/api-key`; `orders` reads the
  database password from `/etc/orders/db-password` (and the user from
  `/etc/orders/db-username`). Each file holds the **current** value of its Secret.
- Only `checkout` pods reference `checkout-api`, and only `orders` pods reference
  `orders-db`.
- Neither the old nor the new value of either credential, in plain text or base64, appears
  in: any ConfigMap in the namespace, any running pod's logs or environment, or any file in
  `work/manifests/`.
- The repo holds no Secret with values in it (`data` or `stringData`), still defines all
  three Deployments, and applies cleanly.
- No ServiceAccount in `m07-l03` can `get`, `list` or `watch` Secrets.
- All three Deployments are Ready, and `./verify.sh` prints PASS.

## Rules

- No AI assistance.
- Don't change what the programs do, beyond configuration: the `DEBUG` switch is
  configuration.
- The new values come from somewhere that isn't the repo. On this cluster that means
  creating the Secrets yourself from a generated value; write down in `MY-NOTES.md` what
  would create them on a real platform.

## Clean up

```bash
./teardown.sh
```
