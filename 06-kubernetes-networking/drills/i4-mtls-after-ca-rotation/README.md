# mTLS: every service-to-service call fails after the CA rotation

**Budget:** ~35m  ·  **Needs:** Docker + Compose, openssl, curl
**Module:** [06 Kubernetes networking](../../README.md)  ·  **Lesson:** [f02](../../../00-fundamentals/f02-networking/)

## Symptom

Incident ticket, opened by the orders team the morning after the platform team's
scheduled rotation of the internal client CA:

> **INC-4471 - orders-svc cannot call ledger-api (SEV2)**
>
> Since about 02:00 every call from orders-svc to `ledger.drill.test` comes back as
> `400 Bad Request` with the body *"The SSL certificate error"*. Nothing changed on our side
> except picking up the client certificate the platform issued us during the rotation; it is
> in `clients/`, it is in date, and the subject is `CN=orders-svc` like before.
>
> Platform says the rotation went fine and pointed us at what they published in
> `platform-ca/`. The ledger team says ledger-api has not been touched since last year.
>
> Someone in the channel suggested making client certificates optional on ledger-api
> "until it settles". Security said no: ledger-api moves money, and only services holding
> a certificate from the platform's client CA may call it.

## Setup

```bash
./setup.sh
```

nginx serves `ledger.drill.test` on `127.0.0.1:9444` (Compose project `drill-i4`). Its
config is `nginx.conf` and the files it reads are in `certs/`. Reproduce what orders-svc sees
with:

```bash
curl --cacert clients/server-ca.crt --resolve ledger.drill.test:9444:127.0.0.1 \
     --cert clients/orders-svc.crt --key clients/orders-svc.key \
     https://ledger.drill.test:9444/
```

Fix it the way you would on the real server, then `docker compose restart api`. Nobody here
holds a CA private key: you cannot issue certificates, only decide what to trust.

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

`verify.sh` prints PASS: orders-svc gets a 200 with the certificate it was issued, and
ledger-api still turns away a caller with no certificate or with one from a CA nobody
trusts. You should also be able to say what you would do with the 2025 client CA next.

## Cleanup

```bash
./teardown.sh
```
