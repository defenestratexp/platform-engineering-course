"""Test-case generator for s3-cert-expiry-inventory.

Builds directories of certificate files only. verify.sh holds the sha256 of the
expected output for each case, never the output itself. Certificates get fresh
keys and serials each run; nothing the output depends on (dates, names, file
layout) is random. `python3 gen.py sample <dir>` writes the practice directory.

Needs the Python `cryptography` package.
"""
import datetime as dt
import os
import random
import sys

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

NOW = dt.datetime(2026, 11, 5, 12, 0, 0)
NOW_ARG = "2026-11-05T12:00:00Z"
_KEY = ec.generate_private_key(ec.SECP256R1())


def cert(not_after, cn=None, org="Example Org", days_valid=397):
    attrs = []
    if cn is not None:
        attrs.append(x509.NameAttribute(NameOID.COMMON_NAME, cn))
    attrs.append(x509.NameAttribute(NameOID.ORGANIZATION_NAME, org))
    name = x509.Name(attrs)
    b = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
         .public_key(_KEY.public_key()).serial_number(x509.random_serial_number())
         .not_valid_before(not_after - dt.timedelta(days=days_valid)).not_valid_after(not_after))
    return b.sign(_KEY, hashes.SHA256()).public_bytes(serialization.Encoding.PEM)


def key_pem():
    return _KEY.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                              serialization.NoEncryption())


BROKEN = (b"-----BEGIN CERTIFICATE-----\nTUlJQmtUQ0NBVGVnQXdJQkFnSVVUaGlzSXNOb3RBQ2VydA==\n"
          b"bm90IGEgY2VydGlmaWNhdGU=\n-----END CERTIFICATE-----\n")


def write(root, rel, data):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as fh:
        fh.write(data)


def at(days=0, hours=0, seconds=0):
    return NOW + dt.timedelta(days=days, hours=hours, seconds=seconds)


def build_sample(root):
    rng = random.Random(3)
    names = ["api.shop.internal", "checkout.shop.internal", "grafana.corp.example", "vault.corp.example",
             "ingress-wildcard", "kafka-broker-0", "kafka-broker-1", "ldap.corp.example",
             "registry.example.com", "webhook.payments"]
    offsets = [-9, 3, 17, 26, 41, 88, 150, 300, -2, 61]
    for n, off in zip(names, offsets):
        write(root, "%s/%s.pem" % (rng.choice(["ingress", "kafka", "misc"]), n),
              cert(at(days=off, hours=rng.randint(0, 23)), cn=n))
    write(root, "ingress/fullchain.pem",
          cert(at(days=12), cn="www.shop.example") + cert(at(days=900), cn="Example Issuing CA 2")
          + cert(at(days=3000), cn="Example Root CA"))
    write(root, "README.txt", b"certs pulled from the ingress secrets, 2026-11-05\n")


def build_edges(root):
    # boundaries around DAYS=30
    write(root, "edge/exactly-at-window.pem", cert(at(days=30), cn="exactly at the window"))
    write(root, "edge/one-second-past.pem", cert(at(days=30, seconds=1), cn="one second past"))
    write(root, "edge/half-day-left.pem", cert(at(hours=12), cn="half a day left"))
    write(root, "edge/half-day-ago.pem", cert(at(hours=-12), cn="expired half a day ago"))
    write(root, "edge/one-second-ago.pem", cert(at(seconds=-1), cn="expired one second ago"))
    write(root, "edge/exactly-a-day-ago.pem", cert(at(days=-1), cn="expired exactly a day ago"))
    write(root, "edge/a-day-and-a-second-ago.pem", cert(at(days=-1, seconds=-1), cn="a day and a second"))
    write(root, "edge/expires-now.pem", cert(at(), cn="expires right now"))
    # no CN at all
    write(root, "edge/no-cn.pem", cert(at(days=3), cn=None, org="Team Without CN"))
    # ties on expiry: path, then position, decides
    t = at(days=7, hours=3)
    write(root, "ties/b.pem", cert(t, cn="tie b"))
    write(root, "ties/a.pem", cert(t, cn="tie a1") + cert(t, cn="tie a2"))
    write(root, "ties-a.pem", cert(t, cn="tie dash"))
    write(root, "ties/a/deeper.pem", cert(t, cn="tie deeper"))
    # bundle: leaf, broken block, intermediate; key in front
    write(root, "bundle/server.pem", key_pem() + cert(at(days=5), cn="server leaf") + BROKEN
          + cert(at(days=20), cn="Intermediate CA") + cert(at(days=4000), cn="Root CA"))
    # CRLF line endings
    write(root, "windows/iis-export.cer", cert(at(days=9), cn="iis.corp.example").replace(b"\n", b"\r\n"))
    # things that are not PEM certificates
    der = x509.load_pem_x509_certificate(cert(at(days=1), cn="der only")).public_bytes(serialization.Encoding.DER)
    write(root, "binary/cert.der", der)
    write(root, "binary/random.bin", bytes(random.Random(9).getrandbits(8) for _ in range(2048)))
    write(root, "keys/only-a-key.pem", key_pem())
    write(root, "notes.md", b"# Cert rotation\n\nSee the runbook.\n")
    write(root, "broken-only.pem", BROKEN)
    write(root, "empty.pem", b"")
    # far future uses GeneralizedTime in the certificate
    write(root, "future/2051.pem", cert(dt.datetime(2051, 3, 1, 0, 0, 0), cn="far future", days_valid=9000))
    # comfortably outside every window used below except the widest
    write(root, "healthy/long-lived.pem", cert(at(days=365), cn="long lived"))


def cases(workdir):
    def d(name, builder):
        root = os.path.join(workdir, name, "certs")
        os.makedirs(root, exist_ok=True)
        if builder:
            builder(root)
        return root

    def c(name, desc, builder, days):
        return {"name": name, "desc": desc, "args": [d(name, builder), str(days), NOW_ARG]}

    return [
        c("sample-30d", "the sample directory, 30 days", build_sample, 30),
        c("sample-0d", "the sample directory, 0 days (expired only)", build_sample, 0),
        c("empty-dir", "an empty directory", None, 30),
        c("no-certs", "files, but no certificates", lambda r: (write(r, "a.txt", b"hello\n"),
                                                             write(r, "k/key.pem", key_pem())), 30),
        c("edges-30d", "boundaries, ties, bundles, junk files, 30 days", build_edges, 30),
        c("edges-0d", "same files, 0 days", build_edges, 0),
        c("edges-wide", "same files, 10000 days", build_edges, 10000),
    ]


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "sample":
        build_sample(sys.argv[2])
    else:
        sys.exit("usage: gen.py sample <dir>")
