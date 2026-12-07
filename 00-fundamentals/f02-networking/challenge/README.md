# f02 challenge: the API endpoint nobody can reach

**Type:** break/fix. **Time:** 30-60 minutes.

## Setup

```bash
./setup.sh       # builds a small private CA and starts the service with docker compose
```

Everything you can change is in `work/`: the compose file, the nginx config, the TLS files
the server uses (`work/tls/`), and the CA material (`work/pki/`, including the intermediate
CA's key, which your team is allowed to issue server certificates with).

Clients find the service as `api.example.test` on port `18443`. In this lab that name isn't
in DNS, so pin it to the loopback address with curl's `--resolve` option:
`--resolve api.example.test:18443:127.0.0.1`. Clients trust exactly one root:
`work/pki/root.crt`.

## The ticket

> **INC-2207: api.example.test unreachable after the cert rotation**
>
> Since this morning's change, every client call to `https://api.example.test:18443/health`
> fails. The change ticket says "rotated the TLS cert, tidied the nginx config, no other
> changes". The client team tried with curl and got an SSL error straight away; someone on
> their side says "the port is open, so it's a cert thing".
>
> Separately, the certificate monitor flagged the new cert: it expires in less than a day.
>
> Clients must keep trusting only our root CA (`pki/root.crt`), and they verify
> certificates properly. No `-k`, no client-side workarounds.

## Done when

- A client that trusts only `work/pki/root.crt` can `GET https://api.example.test:18443/health`
  and gets `200` with body `ok`.
- The certificate the server presents is valid for at least another 30 days.

```bash
./verify.sh      # exit 0 = PASS
./teardown.sh    # stops the container and deletes work/
```

There is more than one fault. `verify.sh` reports the first thing a client trips over.

## Rules

- No AI assistance. Use `curl -v`, `openssl s_client`, `openssl x509`, `docker compose logs`,
  `ss`, `man`.
- Before each change, write down in `MY-NOTES.md` what you think is wrong and what evidence
  says so. One change at a time.
- Don't edit `verify.sh`, and don't replace the root CA.
