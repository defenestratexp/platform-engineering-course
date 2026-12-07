# m06-l05 challenge: half the shop is on the wrong certificate

**Type:** break/fix. **Time:** 30-50 minutes. **Needs:** k3d cluster `practice` with its
default Traefik (`kubectl` context `k3d-practice`), `curl`, `openssl`. Everything lives in
namespace `m06-l05`.

## The ticket

> **WEB-482** · Priority: high
>
> We moved the shop behind the cluster's shared ingress yesterday (change request with
> `manifests/ingress.yaml`, applied exactly as it is). Since then:
>
> - Browsers warn that `https://shop.example.test` "is not secure". Security issued us a
>   proper certificate for both names; it's in `work/pki/` (`shop.crt`, `shop.key`). Clients
>   trust `work/pki/ca.crt`.
> - The product list on the shop is empty: the front end's calls to `/api/...` come back as
>   answered by the storefront instead of the catalog API.
> - The partner integration on `https://api.example.test` gets 404s on every call.
>
> Both apps are healthy and answer fine with `kubectl port-forward`. Please get the shop
> working through the ingress.

## The routing spec

| Request | Must be served by |
|---|---|
| `https://shop.example.test/api` and everything under `/api/` | `catalog-api` |
| every other path on `https://shop.example.test` | `storefront` |
| any path on `https://api.example.test` | `catalog-api` |

Both hostnames must be served over HTTPS with the certificate from `work/pki/`, trusted by
`work/pki/ca.crt`. Each app's reply names the app, the `Host` it saw and the path, so you can
see where a request landed.

## Setup

```bash
./setup.sh
```

To send requests yourself, port-forward to the controller and pin the hostnames to it:

```bash
kubectl -n kube-system port-forward svc/traefik 8443:443 &
curl --cacert work/pki/ca.crt --resolve shop.example.test:8443:127.0.0.1 https://shop.example.test:8443/
```

(If you created your k3d cluster with a published 443, for example
`-p "8443:443@loadbalancer"`, `docker port k3d-practice-serverlb` shows it and you can use that
instead. `verify.sh` uses whichever is available.)

## Done when

- Every row of the routing spec holds, over HTTPS, for both hostnames.
- The certificate presented for each hostname is the issued one: its SAN lists that
  hostname and it chains to `work/pki/ca.crt`.
- `./verify.sh` prints PASS.

## Rules

- The shared Traefik in `kube-system` belongs to the platform team: read its logs as much as
  you like, but don't change its Deployment, Service or configuration. Your fix lives in
  `m06-l05`.
- Don't change the apps (images, config, Deployments). This is a routing and TLS problem.
- Find each fault from evidence first (controller logs, `kubectl describe`, `curl -v`,
  `openssl s_client`), write it down, then fix it. There is more than one.
- Bonus: fix `manifests/ingress.yaml` too, so the next apply doesn't put the faults back.

## Clean up

```bash
./teardown.sh
```
