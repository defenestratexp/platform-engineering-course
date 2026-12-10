#!/usr/bin/env bash
# l01 verify: inspects the PKI in work/ (root, intermediate, server and client leaves),
# checks every field the contract names, then runs a real mutual-TLS handshake with
# openssl s_server/s_client on 127.0.0.1:19101 using exactly the files in work/.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m19/pem.sh"
require_cmd openssl
require_cmd awk
W="$DRILL_DIR/work"
PORT=19101
SERVER_NAMES=(DNS:api.m19.test DNS:api.internal.m19.test IP\ Address:127.0.0.1)
CLIENT_ID='URI:spiffe://m19.test/ns/shop/sa/orders'

[ -d "$W" ] || fail "work/ does not exist. Build your PKI there (see README.md)."
for f in root.crt intermediate.crt server/tls.crt server/tls.key client/tls.crt client/tls.key; do
    [ -s "$W/$f" ] || fail "work/$f is missing or empty."
done

T=$(mktemp -d)
SPID=""
cleanup() { [ -n "$SPID" ] && kill "$SPID" 2>/dev/null; wait "$SPID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT

FAILS=()
f() { FAILS+=("$*"); }

ROOT="$W/root.crt"; INT="$W/intermediate.crt"
openssl x509 -in "$ROOT" -noout 2>/dev/null || fail "work/root.crt is not a PEM certificate."
openssl x509 -in "$INT" -noout 2>/dev/null || fail "work/intermediate.crt is not a PEM certificate."
[ "$(pem_split "$ROOT" "$T/root")" = 1 ] || f "work/root.crt should hold exactly one certificate (the root)."
[ "$(pem_split "$INT" "$T/int")" = 1 ] || f "work/intermediate.crt should hold exactly one certificate."

# --- the two CAs ------------------------------------------------------------------
ca_checks() { # <file> <label> <want pathlen or ''>
    local c=$1 l=$2 want=$3 bc ku kd
    bc=$(cert_ext "$c" basicConstraints)
    case "$bc" in *CA:TRUE*) ;; *) f "$l is not a CA certificate (basicConstraints has no CA:TRUE)." ;; esac
    cert_ext_critical "$c" basicConstraints || f "$l: basicConstraints should be marked critical on a CA."
    if [ -n "$want" ]; then
        case "$bc" in *"pathlen:$want"*) ;; *) f "$l: basicConstraints should carry pathlen:$want (got: ${bc:-none})." ;; esac
    fi
    ku=$(cert_ext "$c" keyUsage)
    case "$ku" in *"Certificate Sign"*) ;; *) f "$l: keyUsage must include keyCertSign (got: ${ku:-none})." ;; esac
    case "$ku" in *"CRL Sign"*) ;; *) f "$l: keyUsage must include cRLSign (got: ${ku:-none})." ;; esac
    cert_ext_critical "$c" keyUsage || f "$l: keyUsage should be marked critical."
    [ -z "$(cert_ext "$c" extendedKeyUsage)" ] || [ "$l" != "the root" ] || f "the root should not carry an extendedKeyUsage."
    read -r kd_algo kd_bits <<<"$(cert_key_desc "$c")"
    case "$kd_algo" in
        rsa) [ "$kd_bits" -ge 3072 ] || f "$l: an RSA CA key must be at least 3072 bits (got $kd_bits)." ;;
        ec)  [ "$kd_bits" -ge 256 ] || f "$l: an EC CA key must be at least 256 bits (got $kd_bits)." ;;
        ed25519) ;;
        *) f "$l: unrecognised key type." ;;
    esac
}
ca_checks "$ROOT" "the root" ""
ca_checks "$INT" "the intermediate" 0

[ "$(cert_subject "$ROOT")" = "$(cert_issuer "$ROOT")" ] || f "the root is not self-signed (its issuer differs from its subject)."
openssl verify -x509_strict -CAfile "$ROOT" "$ROOT" >/dev/null 2>&1 || f "the root does not verify against itself with -x509_strict: $(openssl verify -x509_strict -CAfile "$ROOT" "$ROOT" 2>&1 | grep -i error | head -1)"
[ "$(cert_issuer "$INT")" = "$(cert_subject "$ROOT")" ] || f "the intermediate's issuer is not the root."
[ "$(cert_subject "$INT")" != "$(cert_subject "$ROOT")" ] || f "the intermediate and the root have the same subject name; give each CA its own name."
out=$(openssl verify -x509_strict -CAfile "$ROOT" "$INT" 2>&1) || f "the intermediate does not verify against the root (-x509_strict): $(grep -i error <<<"$out" | head -1)"
na_root=$(cert_not_after "$ROOT"); na_int=$(cert_not_after "$INT")
[ "${na_int:-0}" -le "${na_root:-0}" ] || f "the intermediate outlives the root (notAfter later than the root's)."
[ "$(cert_lifetime_days "$ROOT")" -le 3653 ] || f "the root is valid for more than 10 years."
[ "$(cert_lifetime_days "$INT")" -le 1827 ] || f "the intermediate is valid for more than 5 years."

# --- the leaves ------------------------------------------------------------------
leaf_checks() { # <dir> <label> <want eku> <unwanted eku> <max days>
    local d=$1 l=$2 want=$3 bad=$4 max=$5 n bc eku ku
    n=$(pem_split "$d/tls.crt" "$T/$l")
    if [ "$n" -lt 1 ]; then f "work/$l/tls.crt holds no certificate."; return 1; fi
    [ "$n" -eq 2 ] || f "work/$l/tls.crt should hold the leaf then the intermediate (2 certificates); it holds $n."
    pem_has_private_key "$d/tls.crt" && f "work/$l/tls.crt contains a private key. Certificates and keys are separate files."
    local leaf="$T/$l/0.pem"
    if [ "$n" -ge 2 ]; then
        cmp -s <(openssl x509 -in "$T/$l/1.pem" -outform DER 2>/dev/null) <(openssl x509 -in "$INT" -outform DER 2>/dev/null) \
            || f "work/$l/tls.crt: the second certificate is not work/intermediate.crt (order is leaf first, then intermediate)."
        local i
        for i in $(seq 0 $((n - 1))); do
            cmp -s <(openssl x509 -in "$T/$l/$i.pem" -outform DER 2>/dev/null) <(openssl x509 -in "$ROOT" -outform DER 2>/dev/null) \
                && f "work/$l/tls.crt includes the root. The peer already has the root; sending it is wasted bytes and hides trust-store mistakes."
        done
    fi
    [ "$(cert_issuer "$leaf")" = "$(cert_subject "$INT")" ] || f "the $l leaf is not issued by the intermediate (issuer: $(cert_issuer "$leaf"))."
    [ "$(cert_pub_fp "$leaf")" = "$(key_pub_fp "$d/tls.key")" ] || f "work/$l/tls.key is not the private key for the $l leaf."
    bc=$(cert_ext "$leaf" basicConstraints)
    case "$bc" in *CA:FALSE*) ;; *) f "the $l leaf should say CA:FALSE in basicConstraints (got: ${bc:-none})." ;; esac
    eku=$(cert_ext "$leaf" extendedKeyUsage)
    case "$eku" in *"$want"*) ;; *) f "the $l leaf's extendedKeyUsage must include $want (got: ${eku:-none})." ;; esac
    case "$eku" in *"$bad"*) f "the $l leaf's extendedKeyUsage includes $bad; give it only the purpose it needs." ;; esac
    ku=$(cert_ext "$leaf" keyUsage)
    case "$ku" in *"Digital Signature"*) ;; *) f "the $l leaf's keyUsage must include digitalSignature (got: ${ku:-none})." ;; esac
    case "$ku" in *"Certificate Sign"*) f "the $l leaf's keyUsage includes keyCertSign; a leaf must not be able to sign certificates." ;; esac
    read -r a b <<<"$(cert_key_desc "$leaf")"
    case "$a" in
        rsa) [ "$b" -ge 2048 ] || f "the $l leaf: RSA keys must be at least 2048 bits (got $b)." ;;
        ec)  [ "$b" -ge 256 ] || f "the $l leaf: EC keys must be at least 256 bits (got $b)." ;;
        ed25519) f "the $l leaf uses Ed25519, which most TLS clients and servers still don't accept for certificates; use RSA or ECDSA P-256." ;;
        *) f "the $l leaf: unrecognised key type." ;;
    esac
    [ "$(cert_lifetime_days "$leaf")" -le "$max" ] || f "the $l leaf is valid for $(cert_lifetime_days "$leaf") days; the contract says at most $max."
    [ "$(cert_not_after "$leaf")" -le "${na_int:-0}" ] || f "the $l leaf outlives the intermediate."
    openssl x509 -in "$leaf" -noout -checkend 0 >/dev/null 2>&1 || f "the $l leaf has expired."
    local purpose=sslserver; [ "$want" = "TLS Web Client Authentication" ] && purpose=sslclient
    out=$(openssl verify -x509_strict -purpose "$purpose" -CAfile "$ROOT" -untrusted "$INT" "$leaf" 2>&1) \
        || f "the $l leaf does not verify as $purpose against the root: $(grep -i error <<<"$out" | head -1)"
    return 0
}
leaf_checks "$W/server" server "TLS Web Server Authentication" "TLS Web Client Authentication" 90
leaf_checks "$W/client" client "TLS Web Client Authentication" "TLS Web Server Authentication" 30

SAN=$(cert_ext "$T/server/0.pem" subjectAltName)
for n in "${SERVER_NAMES[@]}"; do
    grep -qF -- "$n" <<<"$(tr ',' '\n' <<<"$SAN" | sed 's/^ *//')" || f "the server leaf's subjectAltName is missing $n (got: ${SAN:-none})."
done
CSAN=$(cert_ext "$T/client/0.pem" subjectAltName)
case ", $CSAN," in *", $CLIENT_ID,"*) ;; *) f "the client leaf's subjectAltName must carry $CLIENT_ID (got: ${CSAN:-none})." ;; esac
grep -q 'DNS:' <<<"$CSAN" && f "the client leaf carries DNS names; a workload identity cert only needs its URI."

# --- what ships: no CA private key anywhere in work/ --------------------------------
root_fp=$(cert_pub_fp "$ROOT"); int_fp=$(cert_pub_fp "$INT")
while IFS= read -r -d '' file; do
    pem_has_private_key "$file" || continue
    kfp=$(key_pub_fp "$file")
    [ -n "$kfp" ] || continue
    rel=${file#"$W"/}
    [ "$kfp" = "$root_fp" ] && f "work/$rel is the ROOT private key. work/ is what gets deployed; the root key stays offline, outside it."
    [ "$kfp" = "$int_fp" ] && f "work/$rel is the intermediate's private key. Issuing keys don't ship to servers or clients."
done < <(find "$W" -type f -print0)
for k in server/tls.key client/tls.key; do
    perms=$(stat -c '%a' "$W/$k" 2>/dev/null || stat -f '%Lp' "$W/$k")
    case "$perms" in 600|400) ;; *) f "work/$k has mode $perms; private keys should be readable by the owner only (600 or 400)." ;; esac
done

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} problem(s) with the PKI in work/ (above)."
fi

# --- a real mutual-TLS handshake with exactly these files -----------------------------
port_open 127.0.0.1 "$PORT" && unrunnable "something is already listening on 127.0.0.1:$PORT; stop it and run again."
openssl s_server -quiet -accept "127.0.0.1:$PORT" -www \
    -cert "$T/server/0.pem" -cert_chain "$T/server/1.pem" -key "$W/server/tls.key" \
    -Verify 2 -verify_return_error -CAfile "$ROOT" >"$T/server.log" 2>&1 &
SPID=$!
wait_for 10 port_open 127.0.0.1 "$PORT" || unrunnable "openssl s_server did not start: $(head -3 "$T/server.log")"

handshake() { # <name or ip> <with client cert: yes|no>
    local args=(-connect "127.0.0.1:$PORT" -CAfile "$ROOT" -verify_return_error -brief -ign_eof)
    case "$1" in
        127.0.0.1) args+=(-verify_ip 127.0.0.1) ;;
        *) args+=(-servername "$1" -verify_hostname "$1") ;;
    esac
    [ "$2" = yes ] && args+=(-cert "$T/client/0.pem" -cert_chain "$T/client/1.pem" -key "$W/client/tls.key")
    printf 'GET / HTTP/1.0\r\n\r\n' | timeout 10 openssl s_client "${args[@]}" 2>&1
}
for n in api.m19.test api.internal.m19.test 127.0.0.1; do
    out=$(handshake "$n" yes)
    grep -q 'Verification: OK' <<<"$out" && grep -q 'HTTP/1.0 200' <<<"$out" \
        || f "mutual TLS to $n failed: $(grep -iE 'error|alert|verif' <<<"$out" | head -2 | tr '\n' ' ')"
done
out=$(handshake api.m19.test no)
grep -q 'HTTP/1.0 200' <<<"$out" && f "the server accepted a connection with no client certificate (the verifier's own server requires one, so this should be impossible: re-run)."
out=$(handshake not-mine.m19.test yes)
grep -q 'Verification: OK' <<<"$out" && f "a client checking the name not-mine.m19.test accepted the server certificate: the SAN list is too broad (a wildcard?)."

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "the handshake checks failed (above)."
fi
pass "a two-tier PKI with correct constraints, names and purposes; mutual TLS works with the files in work/ and no CA key ships"
