# l03 challenge: a release the cluster can prove

**Type:** build to a contract. **Time:** 60-90 minutes. **Needs:** Docker, `jq`, `curl`,
[Trivy](https://trivy.dev/) (or another tool that writes CycloneDX SBOMs from an image),
and cosign 3.x (`setup.sh` downloads a pinned, checksummed release into `.cache/` if it
isn't on your PATH). Setup needs the network once, to pull the registry and base images and
cosign; after that everything runs offline against a registry on `localhost:5011`.

## The ticket

> **PLAT-2311** · Priority: high
>
> The release-notes service is the pilot for signed releases before we switch Binary
> Authorization to enforce on the IL4 clusters. Admission will only accept an image that
> is in our registry, referenced by digest, signed by the release key, and carries two
> attestations from the same key: its SBOM, and SLSA provenance naming our builder. The
> admission rules are written already (`admit.sh` mirrors them). Produce a release that
> passes them, from the app in `work/app/`.

## Setup

```bash
./setup.sh
```

| What | Where |
|---|---|
| a local OCI registry | `localhost:5011` (container `course-registry-m11`) |
| the app (Dockerfile and a static site) | `work/app/` |
| the deployment manifest | `work/deploy.yaml` (still by tag) |
| a SLSA provenance predicate template | `work/provenance.json` |
| the admission check | `./admit.sh <manifest> <public-key>` (read it; don't edit it) |
| cosign, if it wasn't on your PATH | `.cache/cosign-3.1.6` (setup prints an `alias` line) |

## The contract

1. `work/app/Dockerfile` builds **FROM a base image pinned by digest**
   (`alpine:3.22@sha256:...`).
2. The image is built from `work/app/` and pushed to `localhost:5011/m11/notes`.
3. A cosign key pair is in `work/cosign.key` and `work/cosign.pub`.
4. The image's digest carries, all made with that key:
   - a **signature**;
   - a **CycloneDX SBOM** attestation (`--type cyclonedx`) generated from the image itself;
   - a **SLSA provenance v1** attestation (`--type slsaprovenance1`) whose predicate has:
     `runDetails.builder.id` = `https://ci.example.com/builders/m11-l03`; a
     `buildDefinition.buildType` that is a URI; `buildDefinition.externalParameters.source`
     saying where the source came from; and in `buildDefinition.resolvedDependencies` an
     entry whose `digest.sha256` is the base image digest your Dockerfile pins.
5. `work/deploy.yaml` references the image as `localhost:5011/m11/notes@sha256:<digest>`.

There is no transparency log or certificate authority in this lab, so signing is
key-based and offline. With cosign 3 that means a signing config with no services:
`cosign signing-config create --out <file>` writes one, and `--signing-config <file>` uses
it. Verification uses `--insecure-ignore-tlog=true`. The lesson explains what that gives
up.

## Done when

`./verify.sh` prints PASS. It checks the pinned base, that the digest in `deploy.yaml` is
in the registry, that `admit.sh` admits it with your public key, and what the SBOM and
provenance say. Then it checks the controls hold: it pushes an unsigned image, an image
signed and attested with a different key (copying your builder ID), and tries a
by-tag reference and an image from another registry. `admit.sh` must deny all four.

## Rules

- No AI assistance. `cosign <command> --help`, the cosign and SLSA docs, and
  `trivy image --help` are enough.
- Don't edit `admit.sh`, `verify.sh` or `tools.sh`.
- Keep the private key private: don't put it in the image, the manifest or Git. (`work/` is
  git-ignored.)

## Clean up

```bash
./teardown.sh
```

It removes the registry container (and everything pushed to it) and the local
`localhost:5011/m11/*` images. Your `work/` and the cached cosign stay; remove the
`alpine:3.22` and `registry:3` images yourself if you don't want them.
