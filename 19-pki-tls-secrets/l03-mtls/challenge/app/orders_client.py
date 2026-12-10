#!/usr/bin/env python3
"""orders' ledger client. Like ledger.py, this is code you configure, not change: its
settings are in work/orders-client.json.

Configuration keys:
  url             the ledger URL, e.g. https://ledger.m19.test:19301/balance
  connect_to      "host:port" to open the TCP connection to (stands in for DNS)
  service_name    sent as the X-Service-Name header (the legacy identity)
  verify_server   true: check the server's certificate chain against "ca"
  check_hostname  true: also check the certificate's names against the URL's host
  ca              PEM file of the CA certificate(s) trusted to issue SERVER certificates
  cert, key       the client certificate chain (leaf first) and key to present, or null

Prints the response body and exits 0 on HTTP 200; exits 1 on anything else.
ORDERS_CONNECT=host:port overrides connect_to (the grader uses it).
"""
import json
import os
import socket
import ssl
import sys
from urllib.parse import urlsplit

CONF_PATH = sys.argv[1] if len(sys.argv) > 1 else "work/orders-client.json"


def main():
    with open(CONF_PATH) as f:
        conf = json.load(f)
    u = urlsplit(conf["url"])
    host = u.hostname
    connect = os.environ.get("ORDERS_CONNECT") or conf.get("connect_to") or f"{host}:{u.port or 443}"
    chost, cport = connect.rsplit(":", 1)

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    if conf.get("verify_server", True):
        ctx.check_hostname = bool(conf.get("check_hostname", True))
        ctx.verify_mode = ssl.CERT_REQUIRED
        if not conf.get("ca"):
            sys.exit("orders: verify_server is on but ca is not set")
        ctx.load_verify_locations(cafile=conf["ca"])
    else:
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
    if conf.get("cert"):
        ctx.load_cert_chain(conf["cert"], conf.get("key"))

    try:
        raw = socket.create_connection((chost, int(cport)), timeout=10)
        with ctx.wrap_socket(raw, server_hostname=host) as s:
            req = (f"GET {u.path or '/'} HTTP/1.0\r\nHost: {host}\r\n"
                   f"X-Service-Name: {conf.get('service_name', 'orders')}\r\n\r\n")
            s.sendall(req.encode())
            data = b""
            while True:
                chunk = s.recv(4096)
                if not chunk:
                    break
                data += chunk
    except (ssl.SSLError, OSError) as e:
        print(f"orders: request failed: {e}", file=sys.stderr)
        return 1
    head, _, body = data.partition(b"\r\n\r\n")
    status = head.split(b"\r\n", 1)[0].decode(errors="replace")
    print(body.decode(errors="replace").strip())
    if " 200 " not in status + " ":
        print(f"orders: {status}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
