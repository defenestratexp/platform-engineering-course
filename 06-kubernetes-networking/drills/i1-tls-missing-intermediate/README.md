# TLS: fine in the browser, broken everywhere else

**Budget:** ~35m  ·  **Needs:** Docker + Compose, openssl, curl
**Module:** [06 Kubernetes networking](../../README.md)  ·  **Lesson:** [f02](../../../00-fundamentals/f02-networking/)

## Symptom

Incident channel, the morning after a certificate renewal on `api.drill.test`:

> - Support: "Loads fine for me in Chrome, padlock and everything."
> - Partner integrations: "Our Java client fails: `PKIX path building failed: unable to find
>   valid certification path to requested target`."
> - Deploy job: `curl: (60) SSL certificate problem: unable to get local issuer certificate`
> - Someone already checked: the certificate is in date and the name on it is right.

## Setup

```bash
./setup.sh
```

nginx serves `api.drill.test` on `127.0.0.1:9443` (Compose project `drill-i1`). The certificate
files are in `certs/`, nginx's config is `nginx.conf`. `trust/drill-root-ca.crt` is the root CA
that every client trusts; treat it as the operating system's trust store. Reproduce the
deploy job's failure with:

```bash
curl --cacert trust/drill-root-ca.crt --resolve api.drill.test:9443:127.0.0.1 \
     https://api.drill.test:9443/health
```

Fix it the way you would on the real server, then `docker compose restart api`.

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

`verify.sh` prints PASS **and** you can explain why Chrome was fine.

## Cleanup

```bash
./teardown.sh
```
