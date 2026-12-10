# Small openssl helpers shared by the module 19 challenges. Source it after lib/drill.sh:
#
#     . "$DRILL_DIR/../../lib-m19/pem.sh"
#
# Everything here reads certificates and keys; nothing writes outside the directory it is
# given. Works with OpenSSL 3.0 or newer (and LibreSSL for most of it).

# pem_split <bundle> <outdir>: write each certificate in a PEM bundle to <outdir>/0.pem,
# 1.pem, ... in file order. Prints the number of certificates found.
pem_split() {
    local bundle=$1 out=$2
    mkdir -p "$out"
    awk -v dir="$out" '
        /-----BEGIN CERTIFICATE-----/ { f = dir "/" (n + 0) ".pem"; n++; inside = 1 }
        inside { print > f }
        /-----END CERTIFICATE-----/ { inside = 0; close(f) }
        END { print n + 0 }
    ' "$bundle"
}

# pem_has_private_key <file>: 0 if the file contains any PEM private key block.
pem_has_private_key() { grep -qE -- '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----' "$1" 2>/dev/null; }

# Fingerprint of a certificate's public key, and of the public half of a private key.
# Equal fingerprints mean the key belongs to the certificate.
cert_pub_fp() { openssl x509 -in "$1" -noout -pubkey 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256 -r 2>/dev/null | cut -d' ' -f1; }
key_pub_fp()  { openssl pkey -in "$1" -pubout -outform DER 2>/dev/null | openssl dgst -sha256 -r 2>/dev/null | cut -d' ' -f1; }

# cert_ext <file> <extension name>: the extension's text, on one line ("" if absent).
# Names as openssl x509 -ext takes them: basicConstraints, keyUsage, extendedKeyUsage,
# subjectAltName.
cert_ext() {
    openssl x509 -in "$1" -noout -ext "$2" 2>/dev/null | sed 1d | tr -s ' \n' ' ' | sed 's/^ //; s/ $//'
}
# cert_ext_critical <file> <extension name>: 0 if the extension is marked critical.
cert_ext_critical() { openssl x509 -in "$1" -noout -ext "$2" 2>/dev/null | head -1 | grep -q critical; }

cert_subject() { openssl x509 -in "$1" -noout -subject -nameopt RFC2253 2>/dev/null | sed 's/^subject=//'; }
cert_issuer()  { openssl x509 -in "$1" -noout -issuer -nameopt RFC2253 2>/dev/null | sed 's/^issuer=//'; }

# cert_key_desc <file>: "rsa 2048", "ec 256", "ed25519 256", or "unknown 0".
cert_key_desc() {
    local text algo bits
    text=$(openssl x509 -in "$1" -noout -text 2>/dev/null)
    bits=$(sed -n 's/.*Public-Key: (\([0-9]*\) bit).*/\1/p' <<<"$text" | head -1)
    case "$text" in
        *"Public Key Algorithm: rsaEncryption"*) algo=rsa ;;
        *"Public Key Algorithm: id-ecPublicKey"*) algo=ec ;;
        *"Public Key Algorithm: ED25519"*) algo=ed25519; bits=${bits:-256} ;;
        *) algo=unknown ;;
    esac
    echo "$algo ${bits:-0}"
}

# _pem_epoch <openssl date string>: seconds since the epoch (GNU date or BSD date).
_pem_epoch() {
    date -u -d "$1" +%s 2>/dev/null || date -u -j -f '%b %e %T %Y %Z' "$1" +%s 2>/dev/null
}
cert_not_before() { _pem_epoch "$(openssl x509 -in "$1" -noout -startdate 2>/dev/null | cut -d= -f2)"; }
cert_not_after()  { _pem_epoch "$(openssl x509 -in "$1" -noout -enddate 2>/dev/null | cut -d= -f2)"; }
# cert_lifetime_days <file>: notAfter - notBefore, in whole days (rounded up).
cert_lifetime_days() {
    local nb na
    nb=$(cert_not_before "$1"); na=$(cert_not_after "$1")
    [ -n "$nb" ] && [ -n "$na" ] || { echo 999999; return; }
    echo $(( (na - nb + 86399) / 86400 ))
}

# port_open <host> <port>: 0 if something accepts TCP connections there. Runs the probe in
# a subshell so no file descriptor of the caller changes.
port_open() { ( exec 3<>"/dev/tcp/$1/$2" ) 2>/dev/null; }
