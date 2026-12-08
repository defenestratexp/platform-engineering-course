# l03 Supply chain: SBOMs, provenance, signing and admission

By the end you can explain what an SBOM, a provenance attestation and a signature each
prove, place a build on the SLSA levels, sign and attest an image with cosign (key-based and
keyless), and enforce at admission that only images built by your pipeline run, on GKE with
Binary Authorization and on any cluster with a Sigstore or Kyverno policy.

## Why it matters on a platform team

Scanning (l02) tells you what is wrong with an image. It doesn't tell you **where the image
came from**. Without that, a registry is a shared folder: anyone who can push can ship
anything, a tag can be moved to different bytes overnight, and after an incident nobody can
say which commit, which pipeline run and which base image produced the thing that is
running. Supply-chain controls close that gap, and they are platform work: the build system,
the signing identity, the registry and the admission policy all belong to the platform. In
a FedRAMP system they implement CM-14 (signed components), SI-7 (software integrity) and
the SR family (supply chain risk management), and Executive Order 14028 put SBOMs and
secure-development attestations on the federal agenda.

## Concepts

### What the supply chain is

Everything between a developer's commit and a running container: the source repository,
the dependencies it pulls, the base image, the build system, the registry, the deploy
system and the cluster. An attacker who controls any link can put their code in production
without touching your source: a compromised dependency, a build that runs a malicious step,
a stolen registry credential, a moved tag. Each control below answers one question about
an artifact:

| Question | Control |
|---|---|
| What exactly is this? | **digest**: the content hash of the image manifest |
| What is in it? | **SBOM** |
| How, where and from what was it built? | **provenance** |
| Who vouches for it, and has it changed? | **signature** (over the digest) |
| Is it allowed to run here? | **admission policy** that verifies all of the above |

### Digests, tags and pinning

An image reference `registry.example.com/team/app:1.4.0` names a **tag**, a pointer that
anyone with push rights can move. `registry.example.com/team/app@sha256:9f3c...` names a
**digest**: the SHA-256 of the image manifest, which itself lists the digests of the config
and every layer. Change one byte anywhere and the digest changes. So:

- Signatures and attestations are made over a **digest**, never a tag.
- Deployment manifests reference **digests** (GitOps tools and CI can write them; Renovate
  and Dependabot can keep pinned digests up to date).
- Base images are pinned by digest too: `FROM alpine:3.22@sha256:...` keeps the tag for
  humans and the digest for the build. Without it, two builds of the same commit can have
  different base layers.

A multi-platform image has an **index** (manifest list) whose digest covers every platform's
manifest. Pin and sign the index digest, and every node resolves the right platform from it.

### SBOM: the ingredients list

A **software bill of materials** lists the components in an artifact: OS packages,
language libraries, their versions and identifiers (package URLs such as
`pkg:apk/alpine/busybox@1.37.0-r20`), and often licences and hashes. Two formats dominate:
**SPDX** (Linux Foundation, ISO/IEC 5962) and **CycloneDX** (OWASP). Both are JSON
documents a machine can query.

What it's for:

- **Answering "are we affected?" in minutes.** When the next widely used library has a
  critical CVE, you query SBOMs instead of rebuilding and rescanning every image.
- **Rescanning without the image.** A scanner can match an SBOM against new advisories
  (`trivy sbom sbom.json`).
- **Evidence** for customers and assessors of what you ship.

Generate the SBOM **from the built artifact** (Trivy, Syft, or the registry's scanner), not
from the source tree alone: the image contains the base image's packages, which your
source never mentions. An SBOM sitting next to an image proves nothing about which image it
describes; attaching it as a **signed attestation on the digest** does.

### Provenance and attestations

An **attestation** is a signed statement about an artifact. The common envelope is
**in-toto**: a **Statement** with a `subject` (the artifact's name and digest), a
`predicateType` (a URI saying what kind of claim this is) and a `predicate` (the claim),
wrapped in a signed **DSSE** envelope. An SBOM attestation has a CycloneDX or SPDX
document as its predicate; a vulnerability scan result or a test report can be attested the
same way.

**Provenance** is the attestation that says how the artifact was built. SLSA provenance v1
records:

- `buildDefinition.buildType`: what kind of build this was (a URI defined by the builder);
- `buildDefinition.externalParameters`: the inputs a user controlled, such as the source
  repository and commit, and the workflow file;
- `buildDefinition.resolvedDependencies`: everything else that went in, with digests (the
  base image, the toolchain);
- `runDetails.builder.id`: which build platform did it, the identity a verifier trusts.

A verifier then asks precise questions: was this built by **our** builder, from **our**
repository, from a commit on `main`, using an approved base image?

### SLSA levels

**SLSA** (Supply-chain Levels for Software Artifacts) grades how much you can trust
provenance. Its Build track:

| Level | Requirement | What it stops |
|---|---|---|
| Build L0 | nothing | nothing |
| Build L1 | provenance exists, showing how the artifact was built | mistakes; gives you an inventory |
| Build L2 | builds run on a **hosted** build platform that **generates and signs** the provenance | tampering after the build; forged provenance from a laptop |
| Build L3 | the build platform is **hardened**: runs are isolated from each other, and the signing key is out of reach of the build steps the user defines | a malicious build step or tenant forging provenance |

The point of L3: if a user's build script can read the signing key, it can sign anything.
Cloud Build and GitHub Actions (with reusable workflows such as the SLSA generators, or
GitHub artifact attestations) can produce L3-grade provenance; a script on a laptop is L1
at best, whatever it writes into the predicate.

### Signing with cosign: keys, keyless, and the transparency log

**Sigstore** is a set of open tools and public services for signing software:

- **cosign** signs and verifies container images, blobs and attestations, and stores
  signatures in the registry next to the image (as OCI referrers, linked to the image
  digest).
- **Fulcio** is a certificate authority that issues **short-lived certificates** (about
  ten minutes) binding a signing key to an **OIDC identity**: a person's email, or a CI
  workload's identity such as a GitHub Actions workflow or a Google service account.
- **Rekor** is a **transparency log**: an append-only, publicly auditable record of every
  signature. Verifiers check the signature was logged while the certificate was valid.

Two ways to sign:

- **Key-based.** `cosign generate-key-pair`, then `cosign sign --key cosign.key <image@digest>`.
  Verifiers hold the public key. Simple and works offline, but you now have a long-lived
  private key to protect, rotate and revoke. In production keep it in a KMS
  (`--key gcpkms://projects/.../cryptoKeys/...`, `awskms://...`) so it never exists as a
  file.
- **Keyless.** In CI, `cosign sign <image@digest>` with no key: cosign gets an OIDC token for
  the workload, Fulcio issues a certificate for it, the signature is logged in Rekor, and
  the ephemeral key is thrown away. Verifiers check **who** signed, not which key:
  `cosign verify --certificate-identity <workflow-or-service-account> --certificate-oidc-issuer <issuer> <image>`.
  Nothing to rotate, and an identity is easier to write policy about than a key.

Skipping the transparency log (`--insecure-ignore-tlog=true`, as the offline challenge
does) gives up the public, tamper-evident record that would let you detect a stolen key
signing things you never built. Air-gapped and IL5-style environments that can't reach the
public Sigstore services run their own Fulcio, Rekor and timestamp authority, or use
KMS-held keys with their own audit trail.

cosign 3 bundles each signature with its verification material and reads its service
configuration (which Fulcio, Rekor and timestamp authority to use) from a **signing
config**. For offline key-based signing you give it one that lists no services
(`cosign signing-config create --out offline.json`, then `--signing-config offline.json`).

Attestations use the same keys or identities: `cosign attest --type cyclonedx --predicate sbom.json <image@digest>`
and `cosign verify-attestation --type cyclonedx ...`. `cosign tree <image>` lists what is
attached to a digest.

**Notation** (the Notary Project) is the other signing standard for OCI images, using
X.509 certificates; AWS Signer and several registries support it. The admission ideas are
the same.

### Verifying at admission

Signing does nothing until something refuses unsigned images. That is admission control
(see [07/l02](../../07-kubernetes-production/l02-admission-and-policy/)):

- **GKE Binary Authorization.** A **policy** (per project, with per-cluster overrides) says
  which **attestors** must have attested an image before it is admitted, in
  `ENFORCED_BLOCK_AND_AUDIT_LOG` or `DRYRUN_AUDIT_LOG_ONLY` mode. An attestor is a public
  key (often a Cloud KMS key) plus a note in Artifact Analysis; the pipeline creates an
  **attestation** (a signature over the image digest) after its checks pass. Images must be
  referenced by digest. **Break-glass** (an annotation on the pod) admits an image in an
  emergency and writes an audit log entry that should page someone. Exempt images (GKE
  system images, allowlisted patterns) are listed in the policy. Binary Authorization also
  has check-based platform policies (signature, SLSA, vulnerability and freshness checks)
  used mainly for **continuous validation** of running pods; check the docs for which
  checks enforce at admission on your GKE version.
- **Sigstore policy-controller**: a webhook with `ClusterImagePolicy` resources (image
  globs, keys or keyless identities, required attestations with CUE or Rego checks on the
  predicate), opted in per namespace.
- **Kyverno**: `verifyImages` rules (and newer image validation policies) check cosign or
  Notation signatures and attestations, and can rewrite tags to digests at admission.

Whichever you use: roll out in audit or dry-run mode first, exempt the platform's own
system images deliberately, and alert on break-glass use.

### Base images and keeping them fresh

Most of an image's CVEs come from its base. Choose bases that are small (distroless,
Chainguard-style minimal images, `scratch` for static binaries), patched often, and built
reproducibly by someone you trust; pin them by digest; and let a bot raise pull requests
when the digest behind the tag changes. A curated set of approved bases for your own
services is reasonable. Forcing every third-party image onto one in-house "golden" base
usually backfires: the rebased images lag upstream fixes, and the security you wanted moves
further away. Express the requirement as pipeline checks (scan results, non-root user,
signature) instead of as one blessed image.

## Try it

You need Docker, `jq`, Trivy and cosign 3.x (if cosign isn't installed, run the
challenge's `./tools.sh`, which downloads a checksummed copy and prints its path). Work in
a scratch directory.

What does a tag point to?

```bash
docker pull -q alpine:3.22
docker buildx imagetools inspect alpine:3.22 --format '{{json .Manifest}}' | jq -r .digest
docker buildx imagetools inspect alpine:3.22          # the index, and one manifest per platform
```

What's in it?

```bash
trivy image -q --format cyclonedx alpine:3.22 | jq -r '.components[] | [.type, .name, .version] | @tsv' | head
trivy image -q --format cyclonedx alpine:3.22 | jq '.components | length'
```

Sign and verify something offline. A blob is enough to see the mechanism:

```bash
export COSIGN_PASSWORD=demo
cosign generate-key-pair                              # cosign.key (encrypted) and cosign.pub
cosign signing-config create --out offline-signing.json
echo "release 1.0" > notes.txt
cosign sign-blob --key cosign.key --signing-config offline-signing.json --bundle notes.bundle -y notes.txt
cosign verify-blob --key cosign.pub --bundle notes.bundle --insecure-ignore-tlog=true notes.txt    # Verified OK
echo "release 1.1" > notes.txt
cosign verify-blob --key cosign.pub --bundle notes.bundle --insecure-ignore-tlog=true notes.txt    # invalid signature
jq 'keys' notes.bundle
```

The second verify fails because the signature covers the content's hash. An image signature
works the same way over the image digest; the challenge does it against a registry, with
attestations and an admission check.

## Common mistakes

- **Signing a tag.** `cosign sign app:1.4.0` resolves the tag at that moment and signs the
  digest it found; if someone pushed in between, you signed their image. Sign the digest
  your build produced, and deploy that digest.
- **Deploying by tag after signing by digest.** Admission must see the digest, or it can't
  check the signature on what actually runs. Binary Authorization rejects tag references
  for this reason.
- **An SBOM next to the image instead of attested to it.** Anyone can upload a file; only an
  attestation ties a document to a digest and a signer.
- **Hand-written or source-only SBOMs.** They miss the base image's packages.
- **Provenance written by the thing it describes.** A build step that writes its own
  provenance with a key it can read is L1, whatever the JSON says.
- **The signing key as a CI secret file.** It ends up in logs, caches and forks. Use a KMS
  key with IAM, or keyless signing with a workload identity.
- **Verifying only "some signature exists".** A keyless policy without
  `--certificate-identity` (or its equivalent in the admission policy) accepts anything
  signed by anyone with an email address.
- **Turning on enforcement cluster-wide on day one.** System images, operators and
  third-party charts are unsigned; dry-run first, then exempt deliberately.

## AWS ↔ GCP

| Need | Google Cloud | AWS |
|---|---|---|
| Registry | Artifact Registry (remote repositories for pull-through mirroring) | Amazon ECR (pull-through cache rules) |
| SBOMs | Artifact Analysis SBOM generation and export; Trivy/Syft in CI | Amazon Inspector SBOM export; Trivy/Syft in CI |
| Build provenance | Cloud Build generates signed SLSA provenance | GitHub or GitLab artifact attestations, or a provenance step in your own pipeline |
| Signing keys | Cloud KMS / Cloud HSM (`gcpkms://` in cosign) | AWS KMS (`awskms://` in cosign); AWS Signer for Notation signatures |
| Admission enforcement | Binary Authorization (attestors, policies, break-glass, continuous validation) | no managed equivalent: Kyverno, Sigstore policy-controller, or Ratify with Gatekeeper on EKS |

## Check yourself

1. Why must a signature cover a digest, not a tag? What attack does that stop?
2. An SBOM is published in the release notes for every image. What does that prove, and
   what would make it trustworthy?
3. What separates SLSA Build L2 from L3?
4. What do you gain and lose by signing with `--insecure-ignore-tlog` and a key file,
   compared with keyless signing in CI?
5. In keyless verification, what two things must the policy pin, and what happens if it
   pins neither?
6. Binary Authorization is enforcing in prod. A sev-1 fix must ship before the pipeline can
   attest it. What is the mechanism, and what must happen afterwards?

<details>
<summary>Answers</summary>

1. A tag can be moved to other content; a digest is the content's hash. Signing the digest
   means a moved tag points at an image with no valid signature, so a swap after signing
   (or a registry compromise that rewrites a tag) is caught.
2. Only that someone published a document. Attaching it as a signed attestation on the image
   digest, generated by the build platform from the built image, ties it to exactly that
   artifact and a trusted signer.
3. L3 requires a hardened build platform: builds isolated from each other, and the
   provenance signing key unreachable from user-defined build steps, so a malicious step
   can't forge provenance.
4. Gain: works offline with no external services. Lose: a long-lived key to protect and
   rotate, and no public log in which to spot signatures you didn't make; keyless ties each
   signature to a workload identity and records it in Rekor.
5. The certificate identity (who signed: the workflow, service account or email) and the
   OIDC issuer. Without them, any valid Sigstore signature from anyone is accepted.
6. Break-glass: an annotation on the workload admits it despite the policy and writes an
   audit log entry. Afterwards: alert on that log entry, attest the image through the
   pipeline, redeploy normally, and review why the pipeline couldn't keep up.

</details>

## The challenge

[challenge/README.md](challenge/README.md): build an image from a digest-pinned base,
push it to a local registry, generate its SBOM, sign it and attach SBOM and SLSA provenance
attestations with cosign, and deploy it by digest so a provided admission check admits it,
while unsigned, forged, by-tag and foreign images are denied.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 15 "Software Supply Chain"
  (building and storing images, base images, the quarantine workflow, signing and why
  Notary v1 struggled), and ch. 8 "Admission Control".
- *Accelerating DevSecOps on AWS* (Swaraj), ch. 9 (curated base images, image scanning in
  the pipeline) and ch. 7 (blocking pulls of vulnerable images from ECR, and why that is a
  reactive control, not an admission gate).
- [SLSA](https://slsa.dev/): [levels](https://slsa.dev/spec/v1.0/levels),
  [provenance v1](https://slsa.dev/spec/v1.0/provenance).
- [in-toto attestation framework](https://github.com/in-toto/attestation).
- Sigstore: [overview](https://docs.sigstore.dev/),
  [cosign signing containers](https://docs.sigstore.dev/cosign/signing/signing_with_containers/),
  [attestations](https://docs.sigstore.dev/cosign/verifying/attestation/),
  [policy-controller](https://docs.sigstore.dev/policy-controller/overview/).
- SBOM formats: [CycloneDX](https://cyclonedx.org/specification/overview/),
  [SPDX](https://spdx.dev/).
- [OpenSSF Scorecard](https://scorecard.dev/): automated checks of a dependency's own
  repository practices (branch protection, pinned dependencies, signed releases).
- Google Cloud: [Binary Authorization](https://cloud.google.com/binary-authorization/docs/overview),
  [break-glass](https://cloud.google.com/binary-authorization/docs/using-breakglass),
  [Cloud Build provenance](https://cloud.google.com/build/docs/securing-builds/generate-validate-build-provenance),
  [Artifact Analysis SBOMs](https://cloud.google.com/artifact-analysis/docs/sbom-overview).
- AWS: [Signer for container images](https://docs.aws.amazon.com/signer/latest/developerguide/image-signing-prerequisites.html),
  [Inspector SBOM export](https://docs.aws.amazon.com/inspector/latest/user/sbom-export.html).
- Kyverno: [verify images](https://kyverno.io/docs/policy-types/cluster-policy/verify-images/).
- NIST: [SP 800-190](https://csrc.nist.gov/pubs/sp/800/190/final) (image and registry
  risks), [SP 800-218 SSDF](https://csrc.nist.gov/pubs/sp/800/218/final); SP 800-53 Rev. 5
  CM-14, SI-7, SR-4 (provenance), SR-11 (component authenticity).
