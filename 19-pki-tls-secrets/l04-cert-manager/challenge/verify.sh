#!/usr/bin/env bash
# l04 verify: from outside the cluster, TLS handshakes to shop.m19.test and api.m19.test
# through the ingress, checked against the platform's root CA; from inside, a pod that
# trusts only the ConfigMap internal-ca makes the same calls; then it forces a renewal of
# shop-tls and watches the ingress start serving the new certificate.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-m19/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m19/pem.sh"
require_cmd kubectl
require_cmd jq
require_cmd curl
require_cmd openssl
m19_require
NS=m19-l04
CURL_IMAGE=curlimages/curl:8.17.0
kc get crd certificates.cert-manager.io >/dev/null 2>&1 || unrunnable "cert-manager is not installed on $M19_CLUSTER. Run ./setup.sh."
kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist on $M19_CLUSTER. Run ./setup.sh first."

T=$(mktemp -d)
trap 'rm -rf "$T"; kc -n "$NS" delete pod m19-l04-verify --ignore-not-found --wait=false >/dev/null 2>&1' EXIT
FAILS=()
cond() { kc "$@" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}|{.status.conditions[?(@.type=="Ready")].message}' 2>/dev/null; }

# --- the issuer and its root ---------------------------------------------------------
HAVE_ROOT=yes
c=$(cond get clusterissuer m19-l04-ca)
if [ "${c%%|*}" != True ]; then
    FAILS+=("ClusterIssuer m19-l04-ca is not Ready: ${c#*|}")
    HAVE_ROOT=no
else
    rootsecret=$(kc get clusterissuer m19-l04-ca -o jsonpath='{.spec.ca.secretName}')
    kc -n cert-manager get secret "$rootsecret" -o jsonpath='{.data.tls\.crt}' | base64 -d >"$T/root.crt" 2>/dev/null
    if ! openssl x509 -in "$T/root.crt" -noout 2>/dev/null; then
        FAILS+=("could not read the root certificate behind ClusterIssuer m19-l04-ca."); HAVE_ROOT=no
    else
        case "$(cert_ext "$T/root.crt" basicConstraints)" in *CA:TRUE*) ;; *) FAILS+=("the certificate behind m19-l04-ca is not a CA certificate."); HAVE_ROOT=no ;; esac
    fi
fi

# --- the two Certificates -----------------------------------------------------------
for cert in shop-tls api-tls; do
    if ! kc -n "$NS" get certificate "$cert" >/dev/null 2>&1; then
        FAILS+=("there is no Certificate $cert in $NS.")
        continue
    fi
    c=$(cond -n "$NS" get certificate "$cert")
    [ "${c%%|*}" = True ] || FAILS+=("Certificate $cert is not Ready: ${c#*|}")
    ref=$(kc -n "$NS" get certificate "$cert" -o jsonpath='{.spec.issuerRef.kind}/{.spec.issuerRef.name}')
    [ "$ref" = ClusterIssuer/m19-l04-ca ] || FAILS+=("Certificate $cert is issued by '$ref', not ClusterIssuer/m19-l04-ca.")
done
owner=$(kc -n "$NS" get certificate api-tls -o jsonpath='{.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}' 2>/dev/null)
[ -z "$owner" ] || [ "$owner" = Ingress/api ] || FAILS+=("Certificate api-tls should be made by cert-manager from the api Ingress (owner: ${owner:-none}).")
[ -n "$owner" ] || ! kc -n "$NS" get certificate api-tls >/dev/null 2>&1 || FAILS+=("Certificate api-tls was written by hand; the api team gets its certificate from its Ingress annotation.")

served() { # <host> -> leaf PEM on stdout
    openssl s_client -connect "127.0.0.1:$M19_HTTPS_PORT" -servername "$1" </dev/null 2>/dev/null \
        | awk '/-----BEGIN CERTIFICATE-----/{p=1} p{print} /-----END CERTIFICATE-----/{exit}'
}
if [ "$HAVE_ROOT" = no ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} problem(s) (above); the TLS checks need a working issuer first."
fi

# --- from outside: through the ingress on 127.0.0.1 -----------------------------------
for h in shop api; do
    host=$h.m19.test
    # the ingress controller picks up new Secrets within a few seconds: allow it 30
    for _ in $(seq 1 15); do
        code=$(curl -sS -o "$T/body" -w '%{http_code}' --max-time 10 --cacert "$T/root.crt" \
            --resolve "$host:$M19_HTTPS_PORT:127.0.0.1" "https://$host:$M19_HTTPS_PORT/" 2>"$T/err") || true
        [ "$code" = 200 ] && break
        sleep 2
    done
    if [ "$code" != 200 ]; then
        FAILS+=("https://$host (via 127.0.0.1:$M19_HTTPS_PORT), trusting only the platform root: ${code:-000} $(head -1 "$T/err")")
        continue
    fi
    grep -q "Name: $h" "$T/body" || FAILS+=("https://$host answered, but not from the $h service.")
    served "$host" >"$T/$h.pem"
    d=$(cert_lifetime_days "$T/$h.pem")
    [ "$d" -le 90 ] || FAILS+=("the certificate served for $host is valid for $d days; the shop's limit is 90.")
done

# --- from inside: a client that trusts only the ConfigMap internal-ca -----------------
tip=$(kc -n kube-system get svc traefik -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
[ -n "$tip" ] || unrunnable "the Traefik service in kube-system is missing on $M19_CLUSTER."
if ! kc -n "$NS" get configmap internal-ca -o jsonpath='{.data.ca\.crt}' 2>/dev/null | grep -q 'BEGIN CERTIFICATE'; then
    FAILS+=("ConfigMap internal-ca in $NS has no ca.crt.")
else
    kc -n "$NS" delete pod m19-l04-verify --ignore-not-found --wait=true >/dev/null 2>&1
    kc -n "$NS" apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: m19-l04-verify
  namespace: $NS
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  containers:
    - name: c
      image: $CURL_IMAGE
      command: ["sh", "-c"]
      args:
        - |
          for h in shop api; do
            code=\$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --cacert /trust/ca.crt \
              --resolve \$h.m19.test:443:$tip https://\$h.m19.test/ 2>/tmp/e)
            echo "\$h \$code \$(head -c 200 /tmp/e)"
          done
      volumeMounts:
        - {name: trust, mountPath: /trust, readOnly: true}
  volumes:
    - name: trust
      configMap: {name: internal-ca}
YAML
    if wait_for 120 sh -c "[ \"\$(kubectl --context $DRILL_KUBE_CONTEXT -n $NS get pod m19-l04-verify -o jsonpath='{.status.phase}')\" = Succeeded ]"; then
        while read -r h code rest; do
            [ "$code" = 200 ] || FAILS+=("a pod in $NS that trusts ConfigMap internal-ca can't call https://$h.m19.test: ${code} ${rest}")
        done < <(kc -n "$NS" logs m19-l04-verify 2>/dev/null)
    else
        FAILS+=("the in-cluster trust check pod did not finish (kubectl -n $NS describe pod m19-l04-verify).")
    fi
fi

# --- renewal policy and a real renewal --------------------------------------------
if kc -n "$NS" get certificate shop-tls >/dev/null 2>&1 && [ -s "$T/shop.pem" ]; then
    na=$(cert_not_after "$T/shop.pem")
    rt=$(kc -n "$NS" get certificate shop-tls -o jsonpath='{.status.renewalTime}')
    rte=$(_pem_epoch "$rt")
    if [ -z "$rte" ]; then FAILS+=("Certificate shop-tls has no renewal time scheduled.")
    elif [ $(( (na - rte) / 86400 )) -lt 15 ]; then FAILS+=("shop-tls is scheduled to renew only $(( (na - rte) / 86400 )) days before it expires; leave at least 15 days to notice a failed renewal.")
    fi
    if [ ${#FAILS[@]} -eq 0 ]; then
        before=$(openssl x509 -in "$T/shop.pem" -noout -serial)
        rev=$(kc -n "$NS" get certificate shop-tls -o jsonpath='{.status.revision}')
        info "forcing a renewal of shop-tls (revision $rev) and watching the ingress..."
        now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        conds=$(kc -n "$NS" get certificate shop-tls -o json | jq -c --arg now "$now" \
            '[.status.conditions[] | select(.type != "Issuing")] + [{type: "Issuing", status: "True", reason: "ManuallyTriggered", message: "renewal forced by verify.sh", lastTransitionTime: $now, observedGeneration: .metadata.generation}]')
        kc -n "$NS" patch certificate shop-tls --subresource=status --type=merge \
            -p "{\"status\":{\"conditions\":$conds}}" >/dev/null 2>&1 \
            || unrunnable "could not trigger a renewal (kubectl patch --subresource=status needs kubectl 1.24+)."
        renewed() { [ "$(kc -n "$NS" get certificate shop-tls -o jsonpath='{.status.revision}')" -gt "$rev" ] 2>/dev/null; }
        if ! wait_for 90 renewed; then
            FAILS+=("a forced renewal of shop-tls did not complete within 90s: $(cond -n "$NS" get certificate shop-tls | cut -d'|' -f2)")
        else
            new_serial() { [ "$(served shop.m19.test | openssl x509 -noout -serial 2>/dev/null)" != "$before" ]; }
            wait_for 60 new_serial || FAILS+=("shop-tls was renewed, but the ingress still serves the old certificate after 60s.")
        fi
    fi
fi

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} problem(s) (above)."
fi
pass "both hosts serve certificates from the platform CA, clients in the namespace trust it, and renewals reach the ingress"
