# l01 PKI from the ground up

By the end you can design a small private PKI (a root, an issuing intermediate, leaves),
say what every field of a certificate is for and who checks it, build one with `openssl`
that a strict client accepts, and explain why short-lived certificates beat revocation.

[f02](../../00-fundamentals/f02-networking/) covered what a TLS client checks: the chain,
SAN-only name matching, the validity window, and how to issue a leaf from a CA with a CSR.
This lesson is about the CA side: how the hierarchy is shaped, what the constraints on each
certificate do, and how keys, lifetimes and revocation are managed.

## Why it matters on a platform team

The platform team usually runs the internal CAs: the one behind ingress certificates, the
one the mesh uses for workload identity, the one that signs node and webhook certificates.
A wrong constraint on a CA is a security hole that no scanner flags; a lifetime choice
decides whether renewals are routine or an annual outage; and when a CA key leaks, the
blast radius is every certificate it ever signed. You need to read a certificate the way
an auditor and a TLS library do, not just "it has a green padlock".

## Concepts

### What a CA actually asserts

A certificate is a signed statement: "this public key belongs to this name, for these
purposes, between these dates". The signer is a **certificate authority** (CA). Anyone
who trusts the CA's key can check the signature and believe the statement without ever
having met the key's owner.

That is the whole trick, and it moves the problem: now everything depends on which CA keys
a client trusts (its **trust store**) and on what each CA is allowed to sign.

A **PKI** (public key infrastructure) is the set of CAs, policies and processes around
that: who may request a certificate for which name, how requests are checked, where CA keys
live, how long things are valid, and how mistakes are undone.

### The hierarchy: root, intermediate, leaf

```
Root CA            self-signed, key kept offline, valid 10-20 years
  └─ Issuing CA    signed by the root, key online in the issuing service, 2-5 years
       ├─ leaf     api.example.com, 90 days or less
       └─ leaf     spiffe://example.org/ns/shop/sa/orders, hours to days
```

- The **root** is self-signed: its issuer and subject are the same, and it vouches for
  itself. It is trusted only because someone put it into a trust store. Its key is used
  rarely (to sign an intermediate every few years, and a revocation list), so it can stay
  offline: an HSM in a safe, or a cloud CA service's most protected tier.
- An **intermediate** (issuing CA) is signed by the root and does the daily signing. Its
  key is online, so it is the one most likely to leak. When it does, you revoke it with
  the root and issue a new intermediate; the root, and every trust store that holds it,
  stays the same.
- A **leaf** (end-entity certificate) is for a server, a client or a workload. It cannot
  sign other certificates.

Two tiers is the common shape for private PKIs. Public web PKI often has three. More
tiers give finer revocation and policy separation at the cost of longer chains and more
keys to manage.

Separate hierarchies for separate purposes are normal and healthy: one for public-facing
TLS (often a public CA such as Let's Encrypt or Google Trust Services), one for internal
server certificates, one for workload identity in the mesh. Then a trust decision for one
purpose ("which clients may call ledger?") can't be satisfied by a certificate issued for
another ("this is a web server").

### The fields that do the work

`openssl x509 -in cert.pem -noout -text` prints everything. These are the parts a TLS
library acts on:

| Field | What it says | Who checks it |
|---|---|---|
| **Subject**, **Issuer** | distinguished names (`CN=...,O=...`); the issuer of each certificate must equal the subject of the next one up | path building |
| **Serial number** | unique per issuing CA; what a revocation list refers to | revocation checks |
| **Validity** (`notBefore`, `notAfter`) | the window the statement holds | every verifier, against its own clock |
| **Subject public key** | algorithm and size (RSA 2048+, ECDSA P-256/P-384) | policy; TLS libraries reject weak keys |
| **Basic Constraints** | `CA:TRUE` or `CA:FALSE`, and `pathlen` | path validation: only CA:TRUE certificates may sign |
| **Key Usage** | low-level operations: `digitalSignature`, `keyEncipherment`, `keyCertSign`, `cRLSign` | path validation and TLS |
| **Extended Key Usage** (EKU) | purposes: `serverAuth`, `clientAuth`, `codeSigning`, ... | TLS: a server certificate needs `serverAuth`, a client certificate `clientAuth` |
| **Subject Alternative Name** (SAN) | DNS names, IP addresses, URIs, emails the key is for | name matching (SAN only; the CN is ignored) |
| **Subject / Authority Key Identifier** | hashes linking a certificate to its issuer's key | path building when a CA has several keys |
| **Name Constraints** (CAs only, optional) | the only names this CA may issue for, e.g. `.example.internal` | path validation |
| **CRL Distribution Points**, **Authority Information Access** | where to fetch revocation data and the issuer's certificate | revocation checking, some clients' chain fetching |

**Critical** marks an extension the verifier must understand or reject the certificate.
Basic Constraints and Key Usage are marked critical on CAs; that is what RFC 5280 asks.

#### Basic Constraints and pathlen

`CA:TRUE` lets a certificate sign others. `pathlen:N` limits how many CA certificates may
appear below it. An issuing intermediate gets `pathlen:0`: it can sign leaves but not
another CA. Without it, anyone who obtains the intermediate's key, or tricks it into
signing a CSR with `CA:TRUE`, can mint a sub-CA that your clients trust for everything.

A leaf without Basic Constraints is treated as a non-CA by modern libraries, but say
`CA:FALSE` explicitly: some validators and every auditor want it.

#### Key Usage and Extended Key Usage

Key Usage says what the key may do at the cryptographic level. A CA needs `keyCertSign`
(and `cRLSign` if it signs revocation lists). A TLS leaf needs `digitalSignature`; an RSA
leaf used with older RSA key exchange also needs `keyEncipherment` (TLS 1.3 never uses it).

EKU says what the certificate is for. Give each leaf only the purposes it needs. A
certificate with both `serverAuth` and `clientAuth` can be used as either. That's a
convenience until a service's server certificate is accepted by another service as proof
of a client identity, which is how "the web server certificate was used to call the
payments API" findings happen. An EKU on an intermediate restricts everything below it,
which some PKIs use deliberately.

#### SANs for servers and for workloads

Server certificates list DNS names, and IP addresses when clients connect by IP (`IP:`
entries; a DNS entry that looks like an IP does not match). Wildcards (`*.example.com`)
match exactly one label: `a.example.com`, not `example.com` and not `a.b.example.com`.

Workload identity certificates usually carry a single **URI SAN**: a
[SPIFFE ID](https://spiffe.io/docs/latest/spiffe-about/spiffe-concepts/) such as
`spiffe://example.org/ns/shop/sa/orders`. The trust domain (`example.org`) plus a path
names the workload, typically by namespace and ServiceAccount. Istio, Cloud Service Mesh
and Linkerd identities follow this pattern; l03 uses it.

### Trust stores

A **trust store** is the set of CA certificates a client (or server checking clients)
accepts as anchors. There are several on one machine, and confusing them causes most
"works here, fails there" tickets (l02):

- the OS store (`/etc/ssl/certs/ca-certificates.crt` on Debian and Alpine, built by
  `update-ca-certificates` from `/usr/local/share/ca-certificates/`; `/etc/pki/tls/certs`
  on RHEL-likes, built by `update-ca-trust`);
- language runtimes that bring their own: Java's `cacerts`, Python's `certifi`, Node's
  compiled-in list (`NODE_EXTRA_CA_CERTS` adds to it);
- a file named explicitly in configuration (`--cacert`, `ssl_trusted_certificate`,
  `caBundle` on a webhook, `ca.crt` in a Kubernetes Secret).

Two rules for private CAs: **distribute the root, never the issuing key**; and **add to
a store, don't replace it**, or the same client stops trusting public services.

### Lifetimes, rotation and why short wins

Every certificate expires, and expiry is the most common certificate outage there is.
The industry answer is to make expiry frequent enough that renewal has to be automated:

- Public TLS certificates are capped by the CA/Browser Forum's Baseline Requirements.
  The cap was 398 days for years and is scheduled to step down to 47 days by 2029; check
  the current figure before you quote it.
- Internal leaves issued by an automated issuer (cert-manager, a mesh CA) are typically
  24 hours to 90 days. Mesh workload certificates are usually a day or less.
- Intermediates live a few years and are rotated with overlap: issue the new one, start
  issuing from it, let the last leaves from the old one expire.
- Roots live long because replacing a root means updating every trust store. Plan root
  rotation anyway: distribute the new root well before you need it, so both are trusted
  during the changeover.

A leaf must not outlive its issuer: most validators reject a chain where any certificate
has expired, so an intermediate that expires next month quietly caps every leaf under it.

**Renew at about two thirds of the lifetime**. That leaves a third of the lifetime to
notice and fix a failed renewal (l06). cert-manager does exactly this by default.

### Revocation, and why it mostly doesn't work

When a key leaks before its certificate expires, the CA can **revoke** the certificate:

- **CRL** (certificate revocation list): a signed list of revoked serials the CA
  publishes at a URL. Clients must download it, it grows, and it is only as fresh as its
  publication interval.
- **OCSP**: the client (or the server, by **stapling** a recent signed response into the
  handshake) asks the CA's responder about one serial.

In practice many clients **soft-fail**: if the CRL or OCSP responder can't be reached,
they accept the certificate. An attacker who can intercept traffic can usually also block
the revocation check, so revocation protects least exactly when it matters most. Many
internal TLS stacks don't check revocation at all, and Kubernetes doesn't for client
certificates. Public CAs are moving away from OCSP and back to CRLs for privacy and cost
reasons, which makes the point: revocation is plumbing nobody fully trusts.

**Short-lived certificates make revocation nearly unnecessary.** If a workload
certificate lives 24 hours, a stolen key is useful for at most a day, with no client
cooperation needed. That is why meshes use hours-long certificates and why automation, not
revocation, is the real control. Revocation still matters for CAs (revoke a compromised
intermediate, and make sure clients actually check that list) and for long-lived
certificates you can't avoid.

### Where CA keys live

| Key | Where | Why |
|---|---|---|
| Root | offline HSM, or a managed CA's most protected tier | used a few times a year; if it leaks, every trust store must change |
| Issuing intermediate | the issuing service: a managed CA (Google CAS, AWS Private CA), Vault, cert-manager's CA issuer Secret | online by necessity; scope and lifetime limit the damage |
| Leaf | the workload that uses it, readable only by that process | short-lived; generated where it is used, never e-mailed or committed |

The weakest common setup is a CA key in a Kubernetes Secret, readable by whoever can read
Secrets in that namespace (07/l03). It's fine for a lab and for low-value internal CAs;
for anything that signs identities other systems trust, use an external issuer whose key
can't be exported.

## Try it

Everything here runs in a scratch directory with OpenSSL 3.

```bash
mkdir -p ~/pki-try && cd ~/pki-try
```

**1. A root with an explicit config.** `openssl req -x509` adds extensions from the default
config file, which varies by distribution; a small config of your own makes the result
predictable.

```bash
cat > root.cnf <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_root
prompt = no
[dn]
O = Try Lab
CN = Try Lab Root CA
[v3_root]
basicConstraints = critical, CA:true
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
EOF
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out root.key
openssl req -x509 -new -key root.key -config root.cnf -days 3650 -out root.crt
openssl x509 -in root.crt -noout -subject -issuer -ext basicConstraints,keyUsage
```

Subject and issuer are identical; that's what self-signed means.

**2. An intermediate without `pathlen`, and what it allows.** Sign an intermediate with
only `CA:true`, use it to sign a second-level "rogue" CA, and have the rogue CA issue a
leaf for any name it likes:

```bash
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out int.key
openssl req -new -key int.key -subj '/CN=Try Lab Issuing CA' -out int.csr
printf 'basicConstraints=critical,CA:true\nkeyUsage=critical,keyCertSign,cRLSign\n' > ca.ext
openssl x509 -req -in int.csr -CA root.crt -CAkey root.key -CAcreateserial -days 1095 -extfile ca.ext -out int.crt

openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out rogue.key
openssl req -new -key rogue.key -subj '/CN=Rogue Sub CA' -out rogue.csr
openssl x509 -req -in rogue.csr -CA int.crt -CAkey int.key -CAcreateserial -days 30 -extfile ca.ext -out rogue.crt

openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout evil.key -subj '/CN=bank.try.test' -out evil.csr
printf 'subjectAltName=DNS:bank.try.test\nextendedKeyUsage=serverAuth\n' > evil.ext
openssl x509 -req -in evil.csr -CA rogue.crt -CAkey rogue.key -CAcreateserial -days 7 -extfile evil.ext -out evil.crt
cat int.crt rogue.crt > chain.pem
openssl verify -CAfile root.crt -untrusted chain.pem evil.crt
```

`OK`: a certificate for a name you never approved chains to your root. Now reissue the
intermediate with `pathlen:0`, sign the rogue CA again with it, and repeat the last two
commands:

```bash
printf 'basicConstraints=critical,CA:true,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\n' > ca0.ext
openssl x509 -req -in int.csr -CA root.crt -CAkey root.key -CAcreateserial -days 1095 -extfile ca0.ext -out int.crt
openssl x509 -req -in rogue.csr -CA int.crt -CAkey int.key -CAcreateserial -days 30 -extfile ca.ext -out rogue.crt
cat int.crt rogue.crt > chain.pem
openssl verify -CAfile root.crt -untrusted chain.pem evil.crt
```

`path length constraint exceeded`. The rogue CA certificate itself still verifies (a path
length counts the CAs *between* a CA and the leaf), but nothing it signs does.

**3. A leaf with the wrong EKU.** Issue a leaf with `extendedKeyUsage = serverAuth` and
check it for both purposes:

```bash
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out web.key
openssl req -new -key web.key -subj '/CN=web.try.test' -out web.csr
printf 'basicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:web.try.test\n' > web.ext
openssl x509 -req -in web.csr -CA int.crt -CAkey int.key -CAcreateserial -days 30 -extfile web.ext -out web.crt
openssl verify -purpose sslserver -CAfile root.crt -untrusted int.crt web.crt
openssl verify -purpose sslclient -CAfile root.crt -untrusted int.crt web.crt
```

The second fails with `unsupported certificate purpose`. A TLS server checking client
certificates does the same check.

**4. Strict mode.** `-x509_strict` turns on the RFC 5280 checks some libraries apply and
others don't (critical Basic Constraints on CAs, key identifiers present, and so on):

```bash
openssl verify -x509_strict -CAfile root.crt -untrusted int.crt web.crt
```

If something fails here but works in curl, it will fail in a stricter client later.

**5. Read a real chain.** Compare with a public site:

```bash
openssl s_client -connect example.com:443 -servername example.com -showcerts </dev/null 2>/dev/null \
  | awk '/BEGIN CERT/{n++} n==2' | openssl x509 -noout -subject -ext basicConstraints,keyUsage,extendedKeyUsage
```

That's the public intermediate. Look for `CA:TRUE`, usually `pathlen:0`, and often an EKU
limiting everything below it to TLS.

**Clean up:** `cd ~ && rm -rf ~/pki-try`.

## Common mistakes

- **Root key on the same disk as everything else.** If the root is online, the
  intermediate buys you nothing.
- **No `pathlen:0` on the issuing CA.** Anyone who can get a `CA:TRUE` CSR signed has a
  CA your clients trust.
- **Both `serverAuth` and `clientAuth` on every leaf "to be safe".** Now every server
  certificate is a client credential.
- **Names only in the CN.** `x509: certificate relies on legacy Common Name field, use
  SANs instead` (Go), `no alternative certificate subject name matches` (curl).
- **IP addresses as DNS SANs.** `DNS:192.0.2.5` doesn't match a connection to `192.0.2.5`;
  it needs `IP:192.0.2.5`.
- **Shipping the root in the served chain.** Harmless to most clients, but it hides trust
  store mistakes (a client that "works" because it accepted whatever root it was sent is
  a client that would accept an attacker's root).
- **A leaf that outlives its intermediate.** It works until the intermediate expires,
  then every leaf under it fails on the same day.
- **Relying on revocation for internal certificates.** Most internal clients never check.
  Shorten lifetimes instead.
- **Ed25519 leaves for TLS.** Fine in modern OpenSSL, but browsers and many TLS stacks
  still don't accept Ed25519 certificates. Use ECDSA P-256 or RSA 2048+.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Managed private CA | Certificate Authority Service (CAS): CA pools; root and subordinate CAs; HSM-backed keys; tiers differ in features such as whether issued certificates are stored and can be revoked (check the current tier comparison) | AWS Private CA (general-purpose and short-lived certificate modes) |
| Root key protection | CAS keys in Cloud HSM, or bring your own external root and make CAS a subordinate | AWS Private CA with CloudHSM-backed keys; external root supported |
| Public certificates for load balancers | Certificate Manager (Google-managed certificates) and the older Google-managed SSL certificates | AWS Certificate Manager (ACM) public certificates |
| Issuance policy | CA pool issuance policies: allowed key types, maximum lifetime, allowed SANs and EKUs, CEL conditions on requests | certificate templates and IAM conditions on `acm-pca:IssueCertificate` |
| Revocation | CRL publication from CAS (Enterprise tier) | CRL and OCSP from AWS Private CA |
| Audit | Cloud Audit Logs for every issuance | CloudTrail |

## Check yourself

1. Why does an issuing intermediate get `pathlen:0`, and what can go wrong without it?
2. A client rejects a certificate that has `CN=api.example.com` and a SAN of
   `DNS:www.example.com` when connecting to `api.example.com`. Why, and which field do
   you fix?
3. Your internal CA's intermediate expires in 40 days. Leaves are valid for 90 days and
   issued daily. What happens, and when?
4. Why is a 24-hour certificate a better answer to key theft than a 1-year certificate
   plus OCSP?
5. Which file do you hand to a team that needs to trust your internal services, and which
   file do you never hand to anyone?
6. What do Key Usage and Extended Key Usage each restrict? Give one example of each on a
   TLS server certificate.

<details>
<summary>Answers</summary>

1. `pathlen:0` stops it from signing another CA. Without it, a stolen intermediate key or
   a mistakenly signed `CA:TRUE` CSR produces a sub-CA that every client trusting your
   root accepts for any name the hierarchy allows.
2. Name matching uses only the SAN list, and `api.example.com` isn't in it. Reissue with
   `DNS:api.example.com` (and keep `www` if it is still served) in the SAN.
3. Leaves issued now are valid beyond the intermediate's expiry, but validation fails for
   every leaf as soon as the intermediate expires: in 40 days, every certificate under it
   breaks at once. Roll a new intermediate now and issue from it.
4. The stolen key stops working within a day with no client cooperation. OCSP needs every
   client to check, and most soft-fail when the responder is unreachable, which an
   attacker can arrange.
5. The root certificate (public). Never a CA private key, and especially not the root's.
6. Key Usage restricts cryptographic operations (`digitalSignature` for a TLS server
   leaf; `keyCertSign` only on CAs). EKU restricts purposes (`serverAuth` on a server
   certificate; `clientAuth` only on client certificates).

</details>

## Practice more

- [06 drill i1](../../06-kubernetes-networking/drills/i1-tls-missing-intermediate/): a server
  that sends only its leaf.

## The challenge

[challenge/README.md](challenge/README.md): build a two-tier PKI to a written contract
(constraints, names, purposes, lifetimes, key sizes), keep the CA keys out of what ships,
and prove it with a mutual-TLS handshake.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 10 "Identity" (x509 client
  certificates, why they can't be revoked in Kubernetes, SPIFFE identities).
- *Kubernetes Secrets Management* (Soto Bueno & Block), ch. 1 (what is sensitive, and the
  secret lifecycle; certificates and keys are secrets too).
- RFC 5280 (X.509 profile: Basic Constraints, Key Usage, path validation), RFC 6960 (OCSP),
  RFC 6125 / RFC 9525 (service identity and name matching).
- SPIFFE concepts: <https://spiffe.io/docs/latest/spiffe-about/spiffe-concepts/>
- CA/Browser Forum Baseline Requirements: <https://cabforum.org/working-groups/server/baseline-requirements/>
- OpenSSL man pages: `openssl-x509(1)`, `openssl-req(1)`, `openssl-verify(1)`,
  `x509v3_config(5)`.
- Google Cloud: [Certificate Authority Service overview](https://cloud.google.com/certificate-authority-service/docs/ca-service-overview),
  [CA pools and issuance policies](https://cloud.google.com/certificate-authority-service/docs/issuance-policies).
- AWS: [AWS Private CA](https://docs.aws.amazon.com/privateca/latest/userguide/PcaWelcome.html).
