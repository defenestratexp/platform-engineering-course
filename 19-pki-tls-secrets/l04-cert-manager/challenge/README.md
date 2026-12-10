# l04 challenge: the shop's certificates never arrived

**Type:** break/fix. **Time:** 45-75 minutes. **Needs:** Docker, k3d, kubectl, jq, curl,
OpenSSL, about 2 GB of free memory. Runs on its own k3d cluster `course-m19` (context
`k3d-course-m19`), not on `practice`: cert-manager is cluster-wide. Ingress on
`127.0.0.1:19443`, API server on `127.0.0.1:19440`.

## The ticket

> **PLAT-2318** · Priority: high
>
> The shop moved to the new cluster last week and its two hostnames still show the
> ingress controller's default certificate:
>
> - `https://shop.m19.test`: storefront, certificate managed with a `Certificate` object
> - `https://api.m19.test`: API, certificate requested through its Ingress annotation
>
> Both must come from the platform's shop CA (ClusterIssuer `m19-l04-ca`), which the
> platform team set up from `work/manifests/10-platform-pki.yaml` and swears is fine.
> The shop's internal clients trust whatever is in the ConfigMap `internal-ca` in their
> namespace; they can't reach either host either. Renewals must work without anyone
> touching anything: the last outage was a certificate nobody renewed.

## Setup

```bash
./setup.sh
```

Creates (or reuses) the cluster `course-m19` with cert-manager (pinned version, downloaded
once and checksum-verified), and applies `work/manifests/` (a copy of `starter/manifests/`,
the shop's and the platform's repo) to namespace `m19-l04`. Your kubectl context isn't
changed:

```bash
alias kx='kubectl --context k3d-course-m19'
kx -n m19-l04 get certificate,ingress
curl -v --resolve shop.m19.test:19443:127.0.0.1 https://shop.m19.test:19443/
```

Treat `work/manifests/` as Git: fix the manifests and apply them; anything you only change
in the cluster would be reverted by the next deploy.

## Done when

- ClusterIssuer `m19-l04-ca` is Ready, and Certificates `shop-tls` (the explicit one) and
  `api-tls` (created by cert-manager from the `api` Ingress) are Ready and issued by it.
- From outside, `https://shop.m19.test` and `https://api.m19.test` via
  `127.0.0.1:19443`, checked against the platform root only, complete the handshake and
  reach the right service. Served certificates are valid 90 days at most.
- A pod in `m19-l04` that trusts only the ConfigMap `internal-ca` (key `ca.crt`) can call
  both hosts through the ingress.
- `shop-tls` renews at least 15 days before expiry, and when it is renewed the ingress
  serves the new certificate without anyone restarting anything.
- `./verify.sh` prints PASS. It forces a renewal of `shop-tls` and watches the ingress.

## Rules

- No AI assistance.
- Fix the manifests in `work/manifests/` and apply them. The root CA stays a
  cert-manager-issued `Certificate`; don't generate certificates with `openssl` and load
  them as Secrets.
- In `MY-NOTES.md`, for each fault: the command whose output showed it, and the fix.

## Clean up

```bash
./teardown.sh                 # removes m19-l04 and the m19-l04-* cluster objects;
                              # deletes the cluster unless l05 is using it
./teardown.sh --keep-cluster  # keep the cluster for l05
```

`work/` is left alone; `rm -rf work` for a fresh start.
