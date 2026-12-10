# l03 challenge: only orders may move money

**Type:** break/fix. **Time:** 60-90 minutes. **Needs:** Python 3.8+, OpenSSL 3.0+, curl.
Ledger listens on `127.0.0.1:19301`; `verify.sh` briefly uses `127.0.0.1:19302`.

## The ticket

> **SEC-1314** · Priority: critical
>
> During the pentest, the tester called ledger's `/balance` (and worse) with
> `curl -H 'X-Service-Name: orders'` and no client certificate, and ledger treated them
> as orders. They also stood up a fake `ledger.m19.test` on their laptop, pointed orders
> at it, and orders happily sent its requests there.
>
> Requirements from security:
>
> - Ledger accepts a caller only if it presents a certificate from the **workload identity
>   CA**, and only the workload `spiffe://m19.test/ns/shop/sa/orders` may read balances.
>   Other valid workloads get a 403.
> - Orders talks only to the real ledger, as checked against the web PKI root.
> - Workload certificates live 7 days at most.
>
> orders must keep working.

## Setup

```bash
./setup.sh
```

| Path | What |
|---|---|
| `app/ledger.py` | the ledger service; read its docstring for its settings. Don't edit the code. |
| `app/orders_client.py` | orders' ledger client; same, configuration only |
| `work/ledger.json` | ledger's configuration |
| `work/orders-client.json` | orders' client configuration |
| `work/ledger/` | ledger's server certificate chain and key |
| `work/orders/` | the certificate platform issued orders last year, and its key |
| `work/pki/` | `web-root.crt` and `web-ca.crt` (the company web PKI); `workload-ca.crt` and `workload-ca.key` (the workload identity CA, which your team runs) |

Ledger reads its configuration and certificates once at start: after changing them,
`./serve.sh restart`. Its log (including rejected handshakes) is `.run/ledger.log`. Run
orders the way production does:

```bash
python3 app/orders_client.py work/orders-client.json
```

## Done when

- A caller with no client certificate doesn't get past ledger's handshake, whatever
  headers it sends.
- Client certificates from the web PKI, or from any CA other than the workload identity
  CA, are rejected.
- A valid workload certificate for any identity other than exactly
  `spiffe://m19.test/ns/shop/sa/orders` gets a 403, whatever its CN says.
- orders presents a workload certificate (from the workload identity CA, `clientAuth`
  only, that one URI SAN and no other SANs, valid at most 7 days) and gets its balance;
  ledger reports the caller as orders' SPIFFE ID.
- orders refuses to talk to a server whose certificate doesn't chain to the web root, or
  whose certificate is genuine but for a different name.
- `./verify.sh` prints PASS (it mints its own test certificates and runs impostor servers).

## Rules

- No AI assistance.
- Change configuration and certificates only; not `app/`, `serve.sh` or `verify.sh`.
- For each requirement, write down in `MY-NOTES.md` which side enforces it and which
  setting does it.

## Clean up

```bash
./teardown.sh
```

Stops ledger and deletes `work/` and every generated key.
