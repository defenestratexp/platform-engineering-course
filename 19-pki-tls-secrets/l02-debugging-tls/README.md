# l02 Debugging TLS

By the end you can take any "TLS handshake failed" ticket and name the cause from the
evidence: read `openssl s_client` and `x509` output fluently, tell a missing intermediate
from an untrusted root from a name mismatch from a clock problem, and find which trust
store a failing client (often a container image) is really using.

[f02](../../00-fundamentals/f02-networking/) introduced the handshake and the `s_client`
basics; [l01](../l01-pki-fundamentals/) covered what each certificate field means. This
lesson is the method: where to look, in what order, and what each error message is
really telling you.

## Why it matters on a platform team

TLS failures arrive as someone else's symptom: a deploy that "can't reach the API", a
webhook that times out admission, a job that worked on a laptop and fails in CI. The
error text is generic (`certificate verify failed`, `x509: certificate signed by unknown
authority`, `PKIX path building failed`), and the person filing the ticket has usually
already tried `-k`. The platform engineer's job is to find which of a handful of causes it
is, in minutes, and fix it in the right place rather than disabling verification.

## Concepts

### Who decides, and with what

A handshake fails on whichever side decides the other's certificate is unacceptable. Ask
first: **who rejected whom?** The client's error message ("verify failed") means the
client rejected the server's chain. A server that rejects a client certificate usually
sends an alert, and the client reports something like `alert bad certificate`,
`alert certificate required` or `unknown ca` (l03).

The client's decision uses four inputs. Every TLS bug is one of them being wrong:

| Input | Where it comes from | Typical failure |
|---|---|---|
| the chain the server sends | the server's certificate file(s) and config | missing intermediate, wrong order, wrong certificate for this SNI |
| the name the client asked for | the URL host, sent as SNI and checked against the SAN | mismatch, CN-only certificate, connecting by IP |
| the trust store | OS bundle, language runtime bundle, or an explicit CA file | private root not in it, replaced bundle, stale bundle in an old image |
| the clock | the client's own system time | expired, or "not yet valid" |

### The method: reproduce from the failing side

1. **Reproduce with the same name the client uses.** Use `--resolve` or `-servername`
   rather than an IP: without SNI, a multi-certificate server (ingress, load balancer)
   may hand you its default certificate, and you'll debug the wrong thing.
2. **Look at what is actually served**, not at the file you think is deployed:

   ```bash
   openssl s_client -connect 127.0.0.1:8443 -servername api.example.com -showcerts </dev/null
   ```

   Count the certificates in the `Certificate chain` block (`0 s:` is the leaf, `1 s:` the
   next one). Check that each `i:` (issuer) line equals the `s:` (subject) line below it.
3. **Read the verdict line**: `Verify return code: 0 (ok)` or a numbered error. The number
   and text are OpenSSL's; other libraries word the same thing differently (table below).
4. **Decode the leaf** for names and dates:

   ```bash
   openssl s_client -connect 127.0.0.1:8443 -servername api.example.com </dev/null 2>/dev/null \
     | openssl x509 -noout -subject -issuer -dates -ext subjectAltName
   ```

5. **Test against the trust store the failing client uses**, not your laptop's:
   `-CAfile` with the exact file, or run the check inside the client's image.
6. **Only then change something**, one thing at a time, and re-run the same command.

`-brief` gives a compact summary (protocol, cipher, peer certificate, verification result)
and is handy in scripts. `-verify_return_error` makes `s_client` abort on a verify error
instead of continuing, which is what real clients do. `-verify_hostname name` turns on
name checking, which `s_client` doesn't do by default.

### The usual suspects, and how each one looks

| Cause | OpenSSL (`s_client`, curl) | Go | Java | Python |
|---|---|---|---|---|
| server sends no intermediate | `unable to get local issuer certificate` (20) | `x509: certificate signed by unknown authority` | `PKIX path building failed` | `unable to get local issuer certificate` |
| root not in this client's trust store | `self-signed certificate in certificate chain` (19) or 20 | `certificate signed by unknown authority` | `PKIX path building failed` | `self-signed certificate in certificate chain` |
| name not in the SAN | `hostname mismatch` (62); curl: `no alternative certificate subject name matches` | `x509: certificate is valid for X, not Y` | `No subject alternative DNS name matching` | `Hostname mismatch` |
| expired | `certificate has expired` (10) | `x509: certificate has expired or is not yet valid` | `CertificateExpiredException` | `certificate has expired` |
| not yet valid (clock) | `certificate is not yet valid` (9) | same as expired | `CertificateNotYetValidException` | `certificate is not yet valid` |
| wrong purpose (EKU) | `unsupported certificate purpose` (26) | `x509: certificate specifies an incompatible key usage` | `Extended key usage does not permit use for TLS` | `unsupported certificate purpose` |
| key doesn't match certificate | the **server** fails to start: `key values mismatch` | `tls: private key does not match public key` | keystore load error | `KEY_VALUES_MISMATCH` |

Notice that Go and Java collapse the first two rows into one message. "Unknown authority"
means either the server didn't send the chain or you don't trust its root; `s_client
-showcerts` tells you which in one command.

### Missing intermediates

The server must send its leaf followed by every intermediate up to (not including) the
root. A server configured with only the leaf works in browsers that cache or fetch
intermediates (AIA fetching) and fails in curl, Go, Java, Python and every container.

How to see it: `s_client -showcerts` shows only `0 s:` and the leaf's `i:` names a CA you
don't see. Fix it on the **server**, by serving a bundle (leaf first, then
intermediates). Adding the intermediate to clients' trust stores "works" but is the wrong
fix: every client, forever, and it breaks again when the intermediate rotates.

### Name mismatches

The client checks the name it **asked for** (the URL host) against the SAN list. Causes:

- The SAN list lacks the name (a new alias, an internal vs external name, an added
  region).
- The client connects by IP, or by a Kubernetes Service name (`api.shop.svc`), and the
  certificate only has the public name.
- No SNI was sent, so the server presented its default certificate.
- `ExternalName` Services and CNAMEs: the client still asks for (and checks) the name it
  used, not the target's name.

Fix the certificate (add the SAN) or fix the name the client uses. Never "fix" it with
`InsecureSkipVerify` or `-k`: that removes all authentication, not just the name check.

### Time

`notBefore` in the future ("not yet valid") almost always means a clock: the issuing
machine's was fast, or the client's is slow (a VM restored from a snapshot, an embedded
device without NTP, a container on a host with a broken clock). Expired certificates are
the opposite and much more common: nobody renewed, or a renewal happened but the server
never reloaded the new file (l06).

Check both clocks: `date -u` on the client, and the certificate's dates. Fix the clock if
it's the clock; reissue if the certificate's dates are wrong. Many issuers backdate
`notBefore` by a few minutes on purpose to tolerate small skews.

### Trust stores in containers

The most common "works on my machine" TLS failure is a container image whose trust store
isn't the one you think:

- `FROM scratch` and distroless-static images have **no** CA bundle unless you copy one in.
- Alpine and Debian slim images ship the public bundle (`ca-certificates`) but not your
  private root. Add it the distribution's way: copy the PEM into
  `/usr/local/share/ca-certificates/` (with a `.crt` extension) and run
  `update-ca-certificates`, which **appends** it to `/etc/ssl/certs/ca-certificates.crt`.
- Setting `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE` or Java's
  `-Djavax.net.ssl.trustStore` to a file containing only your root **replaces** the bundle:
  internal calls work and every call to a public API breaks.
- Runtimes with their own stores ignore the OS bundle: Java (`cacerts`, import with
  `keytool`), Python's `requests` (uses `certifi` unless told otherwise), Node (use
  `NODE_EXTRA_CA_CERTS`).
- On Kubernetes, prefer mounting the bundle (a ConfigMap distributed by trust-manager,
  l04) over baking it into images: images outlive root rotations.

To see what a container trusts:

```bash
docker run --rm --entrypoint sh IMAGE -c 'ls -l /etc/ssl/certs/ca-certificates.crt; grep -c "BEGIN CERT" /etc/ssl/certs/ca-certificates.crt; env | grep -iE "ssl|ca_bundle"'
```

### Server-side: key mismatch and chain order

A server refuses to start when its private key doesn't belong to its certificate. It
happens after renewals that generate a new key, when the deploy picks up the new
certificate and keeps the old key. Compare the public keys:

```bash
diff <(openssl x509 -in tls.crt -noout -pubkey) <(openssl pkey -in tls.key -pubout) && echo match
```

Certificates in the wrong order (intermediate first) confuse some servers and some clients.
The leaf goes first.

### What not to do

- `curl -k`, `verify=False`, `InsecureSkipVerify: true`, `NODE_TLS_REJECT_UNAUTHORIZED=0`
  as a fix. It turns authentication off for that client; it doesn't fix anything, and it
  tends to stay in code for years.
- Adding a leaf certificate to a trust store ("pinning by accident"). It breaks at the
  next renewal.
- Restarting the client and hoping. Certificates don't change by themselves, but a
  server that loaded a new certificate does; find out which happened.

## Try it

Make a small CA and a leaf as in [l01](../l01-pki-fundamentals/), then break it on purpose.

```bash
mkdir -p ~/tls-try && cd ~/tls-try
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.crt \
  -subj '/CN=Try Root' -days 30 -addext 'keyUsage=critical,keyCertSign,cRLSign'
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout web.key -out web.csr -subj '/CN=web.try.test'
printf 'subjectAltName=DNS:web.try.test\nextendedKeyUsage=serverAuth\n' > web.ext
openssl x509 -req -in web.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 7 -extfile web.ext -out web.crt
openssl s_server -accept 127.0.0.1:19480 -cert web.crt -key web.key -www -quiet &
SRV=$!
```

**1. The right check passes:**

```bash
curl -sS -o /dev/null -w '%{http_code}\n' --cacert ca.crt --resolve web.try.test:19480:127.0.0.1 https://web.try.test:19480/
```

**2. Wrong name, two ways.** By IP, then with another name:

```bash
curl -sS --cacert ca.crt https://127.0.0.1:19480/ -o /dev/null
curl -sS --cacert ca.crt --resolve other.try.test:19480:127.0.0.1 https://other.try.test:19480/ -o /dev/null
```

**3. The system trust store doesn't know your root:**

```bash
curl -sS --resolve web.try.test:19480:127.0.0.1 https://web.try.test:19480/ -o /dev/null
```

**4. Same failure through `s_client`, with the reason code:**

```bash
openssl s_client -connect 127.0.0.1:19480 -servername web.try.test -verify_return_error </dev/null 2>&1 | grep -E 'verify error|Verify return'
```

**5. Clock.** Pretend the client is 10 days in the future:

```bash
openssl verify -CAfile ca.crt -attime $(( $(date +%s) + 10*86400 )) web.crt
```

**6. A key that doesn't match.** Make a new key and try to serve the old certificate with
it on another port:

```bash
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out other.key
openssl s_server -accept 127.0.0.1:19481 -cert web.crt -key other.key -www -quiet
```

It refuses to start: `key values mismatch`.

**Clean up:**

```bash
kill $SRV; cd ~ && rm -rf ~/tls-try
```

## Common mistakes

- **Testing without SNI** (`openssl s_client -connect ip:443` alone) and debugging the
  default certificate.
- **Trusting "it works in the browser"**: browsers fetch missing intermediates and have
  their own trust stores.
- **Adding the intermediate to the client** instead of fixing the server's bundle.
- **Replacing a container's CA bundle** with a single internal root.
- **Renewing the certificate and not reloading the server.** nginx, HAProxy, Envoy with
  static files, and most apps read certificates once at start; the new file on disk is
  invisible until a reload.
- **Changing several things at once.** You'll fix it and not know which change mattered,
  or fix one fault and hide another.
- **Leaving `-k` in a script "temporarily".**

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| See what a load balancer serves | `gcloud compute ssl-certificates describe` / `gcloud certificate-manager certificates describe`, then `s_client` against the LB address with `-servername` | `aws acm describe-certificate`, then `s_client` against the LB |
| Certificate status for managed certs | Certificate Manager shows provisioning state and authorization problems (DNS or load balancer authorization) | ACM shows validation status (DNS or email) |
| Backend TLS from the LB | backend service protocol HTTPS/HTTP2; the LB doesn't validate backend certificates unless you configure backend authentication (check the current docs) | ALB to targets over HTTPS doesn't validate target certificates |
| Trust for workloads | mount a bundle (ConfigMap) or bake into images; Secret Manager or CAS for private roots | the same; AWS Private CA root distributed the same way |

## Check yourself

1. Go says `x509: certificate signed by unknown authority`. What two causes does that
   cover, and which single command tells them apart?
2. A cron job in an Alpine image fails against an internal API but curl on the node works.
   What do you check first?
3. Someone fixed a container trust problem by setting `SSL_CERT_FILE=/etc/internal-root.pem`.
   What broke?
4. `s_client` shows `Verify return code: 9 (certificate is not yet valid)`. What are the
   two possible culprits, and how do you tell which?
5. After a renewal, the server process won't start. What is the most likely cause, and the
   one-line check?
6. Why does `openssl s_client -connect 192.0.2.5:443` without `-servername` sometimes show a
   completely different certificate?

<details>
<summary>Answers</summary>

1. The server didn't send its intermediate, or the client doesn't trust the root.
   `openssl s_client -showcerts -servername NAME` shows whether the chain is complete;
   then `-CAfile` with the client's bundle shows whether the root is trusted.
2. What trust store that image uses and whether it contains the internal root: the node
   has the root installed, the image doesn't.
3. Every public endpoint the job calls: the variable replaced the bundle with one root.
4. The issuer's clock (notBefore set in the future) or the client's clock (behind). Compare
   `date -u` on the client with the certificate's `notBefore`.
5. The new certificate was deployed with the old key. Compare
   `openssl x509 -noout -pubkey` of the certificate with `openssl pkey -pubout` of the key.
6. No SNI was sent, so a server hosting several names returned its default certificate.

</details>

## Practice more

- [06 drill i1](../../06-kubernetes-networking/drills/i1-tls-missing-intermediate/):
  the missing-intermediate failure in isolation.

## The challenge

[challenge/README.md](challenge/README.md): six internal services fail TLS in six
different ways, one of them inside a container image. Fix each in the right place.

## Further reading

- *Networking and Kubernetes* (Strong & Lancey), ch. 5 (Ingress TLS, and why `ExternalName`
  breaks SNI and name checks).
- *Production Kubernetes* (Rosso et al.), ch. 6 "Service Routing" (TLS termination,
  passthrough and SNI at the ingress).
- *Cloud Native DevOps with Kubernetes*, 2nd ed. (Domingus & Arundel), ch. 9 (Ingress TLS
  with cert-manager).
- OpenSSL man pages: `openssl-s_client(1)`, `openssl-verify(1)` (the error codes),
  `openssl-x509(1)`.
- curl: [SSL certificate verification](https://curl.se/docs/sslcerts.html).
- Debian/Alpine: `update-ca-certificates(8)`.
- Google Cloud: [Certificate Manager troubleshooting](https://cloud.google.com/certificate-manager/docs/troubleshooting).
