# l01 challenge: a PKI that a strict client accepts

**Type:** build to a contract. **Time:** 45-75 minutes. **Needs:** OpenSSL 3.0+, bash.
Nothing runs in the background except a short-lived `openssl s_server` that `verify.sh`
starts and stops on `127.0.0.1:19101`.

## The ticket

> **PLAT-2207** · Priority: normal
>
> The shop's internal API is getting mutual TLS before the security review. We don't want
> another "self-signed cert from a blog post" setup: build a proper two-tier PKI for it, a
> root and an issuing CA, and issue the API's server certificate and the first client
> certificate (for `orders`). Security will check it against the PKI standard below, and
> the deploy job copies `work/` to the servers as-is.

## Setup

None. Work in `work/` (git-ignored); keep anything that must not ship somewhere else, for
example an `offline/` directory next to it (also git-ignored).

## Contract

`work/` contains exactly what gets deployed:

| File | What |
|---|---|
| `work/root.crt` | the root CA certificate (the trust anchor clients get) |
| `work/intermediate.crt` | the issuing CA certificate, signed by the root |
| `work/server/tls.crt`, `work/server/tls.key` | the API's certificate chain and key |
| `work/client/tls.crt`, `work/client/tls.key` | orders' client certificate chain and key |

**CAs**

- The root is self-signed, `CA:TRUE`; the intermediate is signed by the root, `CA:TRUE`
  with `pathlen:0`. Give them different names.
- Both: Basic Constraints and Key Usage marked critical; Key Usage includes `keyCertSign`
  and `cRLSign`. The root carries no Extended Key Usage.
- Keys: RSA 3072 bits or more, or ECDSA 256 bits or more.
- Root valid 10 years at most; intermediate 5 years at most and not past the root.
- Both pass `openssl verify -x509_strict`.

**Leaves** (both issued by the intermediate)

- `CA:FALSE`; Key Usage includes `digitalSignature` and not `keyCertSign`.
- Keys: RSA 2048+ or ECDSA 256+.
- Neither outlives the intermediate.
- `tls.crt` holds the leaf, then the intermediate: 2 certificates, in that order, no
  root, no private key. `tls.key` is the leaf's key, mode `600` or `400`.
- **Server:** valid 90 days at most; EKU `serverAuth` only; SANs include
  `api.m19.test`, `api.internal.m19.test` and the IP address `127.0.0.1`, and nothing that
  would also match other names.
- **Client:** valid 30 days at most; EKU `clientAuth` only; one SAN:
  `URI:spiffe://m19.test/ns/shop/sa/orders` and no DNS names.

**What ships**

- No CA private key (root or intermediate) anywhere under `work/`.

`verify.sh` checks all of the above, then serves `work/server/` with `openssl s_server`
requiring a client certificate signed under `work/root.crt`, and connects with
`work/client/` as `api.m19.test`, `api.internal.m19.test` and `127.0.0.1`, verifying
hostnames and IPs strictly.

## Done when

`./verify.sh` prints PASS.

## Rules

- No AI assistance.
- No certificate tools other than `openssl` (no `cfssl`, `mkcert`, `step`): the point is
  to know what every extension line does.
- Write down in `MY-NOTES.md` where each private key lives and who would hold it on a real
  platform.

## Clean up

`rm -rf work offline` when you're done. Nothing else is left behind.
