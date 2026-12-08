# l02 challenge: the 1.7 GB geo-lookup image

**Type:** break/fix to a contract. **Time:** 60-90 minutes. **Needs:** Docker 24+ with
BuildKit, internet access for base images and PyPI, `python3` and `curl` for `verify.sh`.

## The ticket

> **PLAT-2290** · geoip-lite image fails the platform image review
>
> The review bot flagged `geoip-lite` on every count: the image is 1.7 GB, runs as root,
> has no health check or provenance labels, and a scan of `docker history` turned up the
> geo vendor's download token. Someone also noticed a developer's `.env` inside the image.
> CI is slow too: a one-line code change takes over fifteen seconds to rebuild, because the
> vendor download and the dependency install run every time.
>
> Fix the image, not the service. Rotate-the-token is in hand; make sure the new one never
> lands in the image.

## Setup

```bash
./setup.sh
```

copies `starter/` to `work/`: the service (`app/`), `requirements.txt`, the vendor download
script (`tools/fetch-assets.sh`, slow on purpose, it stands in for a large download), a
developer's `.env`, and the `Dockerfile` as it is today. Everything you change is in `work/`.

## How CI builds it

From inside the build context (verify.sh uses a temporary copy of `work/`, with its own
fresh `.env` and token):

```bash
docker build \
  --secret id=asset_token,env=ASSET_TOKEN \
  --build-arg ASSET_TOKEN="$ASSET_TOKEN" \
  --build-arg VERSION=2.41.0 --build-arg VCS_REF=4f2a9c1e0b7d \
  -t course-m04-l02-geoip:verify .
```

The pipeline still passes the token as a build argument too, because older jobs need it. Your
image must not depend on that. To try it yourself, export any `ASSET_TOKEN` that starts with
`ast_` followed by at least 16 characters.

## The contract

1. **Builds** with CI's command above.
2. **Size:** at most **225 MB**, as `docker image inspect -f '{{.Size}}'` reports it.
3. **Non-root:** the image config sets a non-root user, and the running service's UID
   (`GET /info`) isn't 0.
4. **No secrets:** neither the vendor token nor anything from `.env` appears in any file of
   any layer, in `docker history --no-trunc`, or in `docker image inspect`. The licensed geo
   database must still be in the image (`GET /info` shows `"assets": "licensed"`).
5. **Health:** the image has a `HEALTHCHECK`, and Docker reports the container `healthy`
   within 90 seconds.
6. **Labels:** `org.opencontainers.image.version` and `org.opencontainers.image.revision`
   carry the `VERSION` and `VCS_REF` CI passed; `org.opencontainers.image.source` is set.
7. **Serves** on port 8000: `/healthz` returns 200 and `/lookup/<ip>` works.
8. **Cache:** after a one-line change to `app/main.py`, the rebuild takes **under 8 seconds**
   and reuses the layer holding the installed dependencies unchanged. After a change to
   `requirements.txt`, that layer **is** rebuilt.

## Done when

`./verify.sh` prints PASS. It builds a copy of `work/` three times (cold, after a code
change, after a dependency change), unpacks the image with `docker save` to search every
layer, inspects the config and history, and runs the container. A slow code-only rebuild is
retried once before it counts. The cold build pulls base images and can take a few minutes.

## Rules

- No AI assistance. The Dockerfile reference, the BuildKit docs, `docker history`,
  `docker image inspect` and `docker build --progress=plain` are your tools.
- Don't change `app/` (beyond what verify's probe does to its copy), `tools/fetch-assets.sh`
  or the versions in `requirements.txt`.
- Measure before and after: write down the size and the code-only rebuild time of the
  starting image first.

## Clean up

```bash
./teardown.sh
```

removes `course-m04-l02-*` containers and images. BuildKit's cache is shared with the rest of
your builds, so it is left alone; `docker builder prune` reclaims it when you want the space.
