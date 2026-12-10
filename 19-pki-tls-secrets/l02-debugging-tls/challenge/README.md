# l02 challenge: six services, six TLS failures

**Type:** break/fix. **Time:** 60-90 minutes. **Needs:** OpenSSL 3.0+, curl, Docker (for
one of the six). Ports `127.0.0.1:19401-19406`.

## The ticket

> **INC-5120** · SEV3 · opened by the service desk
>
> Since the platform migration, six internal services are failing for some or all of
> their callers. Reports so far:
>
> - **billing**: "works in Chrome, fails from every script and service"
> - **search**: callers get a name error; "the cert says search.m19.test right there in
>   the subject"
> - **reports**: started failing right after this morning's renewal
> - **ledger**: down for everyone since the weekend
> - **payments**: the server itself won't come up after last night's renewal
> - **inventory**: the server looks fine to everyone, but the nightly `inventory-sync`
>   job (built from `work/client/`) has failed every night since it moved into a container
>
> Whoever picks this up: no `-k`, no turning verification off anywhere. The internal root
> in `work/pki/root.crt` is the only trust anchor for these services.

## Setup

```bash
./setup.sh
```

It generates the internal PKI and starts one TLS server per service on 127.0.0.1:

| Service | Name | Port |
|---|---|---|
| billing | `billing.m19.test` | 19401 |
| search | `search.m19.test` | 19402 |
| reports | `reports.m19.test` | 19403 |
| ledger | `ledger.m19.test` | 19404 |
| inventory | `inventory.m19.test` | 19405 |
| payments | `payments.m19.test` | 19406 |

Each server presents `work/endpoints/SERVICE/tls.crt` (leaf first, then any intermediates)
with the key in `work/endpoints/SERVICE/tls.key`. Like a real server, it reads them only
at start: after changing files, run `./serve.sh restart` (`./serve.sh status` shows what's
running; logs are in `.run/`). The names don't resolve; use `--resolve NAME:PORT:127.0.0.1`
with curl and `-servername NAME` with `s_client`.

`work/pki/` holds the internal root and the issuing CA, including the issuing CA's key: in
this lab you are also the team that issues certificates. On a real platform you'd request
them from the issuing service.

## Done when

- A client that trusts only `work/pki/root.crt`, connecting by each service's name,
  completes the handshake and gets HTTP 200 from all six.
- No served certificate expires within 14 days.
- The image built from `work/client/` can call `https://inventory.m19.test:19405/` with its
  own trust store and no extra flags, and still trusts the public CAs it trusted before.
- `./verify.sh` prints PASS.

## Rules

- No AI assistance.
- Diagnose before you fix. For each service write the evidence (the exact command and the
  line of output that told you) in `MY-NOTES.md` before changing anything.
- Don't edit `serve.sh`, `verify.sh` or the internal root.

## Clean up

```bash
./teardown.sh
```

Stops every server, removes the test image, and deletes `work/` and the generated keys.
