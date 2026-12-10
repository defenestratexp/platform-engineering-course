#!/usr/bin/env python3
"""ledger: the service that moves money. Treat this file as the vendor's code: you change
its configuration (work/ledger.json), not the program.

Configuration keys:
  listen        "host:port" to bind (keep it on 127.0.0.1)
  cert, key     the server certificate chain (leaf first) and its private key
  client_auth   "none" | "optional" | "required": whether a client certificate is asked for,
                and whether the handshake fails without one
  client_ca     PEM file of the CA certificate(s) trusted to issue CLIENT certificates
  authorize     how a caller's identity is worked out and checked:
                  {"mode": "cn-prefix", "allow": [...]}
                      legacy: identity = the client certificate's subject CN, or, when no
                      certificate was sent, the X-Service-Name request header (kept for the
                      migration); allowed if it starts with any entry in "allow"
                  {"mode": "spiffe-id", "allow": [...]}
                      identity = a URI SAN of the client certificate; allowed only if it
                      equals an entry in "allow"

GET /balance answers 200 {"caller": ..., "balance": ...} when the caller is allowed,
403 when it isn't, and 401 when there is no identity at all.
"""
import json
import socket
import ssl
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONF_PATH = sys.argv[1] if len(sys.argv) > 1 else "work/ledger.json"


def load_conf(path):
    with open(path) as f:
        conf = json.load(f)
    for k in ("listen", "cert", "key", "client_auth", "authorize"):
        if k not in conf:
            sys.exit(f"ledger: {path}: missing key {k!r}")
    if conf["client_auth"] not in ("none", "optional", "required"):
        sys.exit(f"ledger: client_auth must be none, optional or required, not {conf['client_auth']!r}")
    mode = conf["authorize"].get("mode")
    if mode not in ("cn-prefix", "spiffe-id"):
        sys.exit(f"ledger: authorize.mode must be cn-prefix or spiffe-id, not {mode!r}")
    if conf["client_auth"] != "none" and not conf.get("client_ca"):
        sys.exit("ledger: client_auth is on but client_ca is not set")
    return conf


def tls_context(conf):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(conf["cert"], conf["key"])
    ctx.verify_mode = {"none": ssl.CERT_NONE, "optional": ssl.CERT_OPTIONAL,
                       "required": ssl.CERT_REQUIRED}[conf["client_auth"]]
    if conf["client_auth"] != "none":
        ctx.load_verify_locations(cafile=conf["client_ca"])
    return ctx


def identity(conf, peer, headers):
    """Returns the caller's identity string, or None."""
    mode = conf["authorize"]["mode"]
    if mode == "spiffe-id":
        uris = [v for (k, v) in (peer or {}).get("subjectAltName", ()) if k == "URI"]
        return uris[0] if len(uris) == 1 else None
    # cn-prefix (legacy)
    if peer:
        for rdn in peer.get("subject", ()):
            for (k, v) in rdn:
                if k == "commonName":
                    return v
    return headers.get("X-Service-Name")


def allowed(conf, ident):
    allow = conf["authorize"].get("allow", [])
    if conf["authorize"]["mode"] == "spiffe-id":
        return ident in allow
    return any(ident.startswith(a) for a in allow)


class Handler(BaseHTTPRequestHandler):
    server_version = "ledger/1.4"

    def handle(self):
        try:
            self.request.do_handshake()
        except (ssl.SSLError, OSError) as e:
            self.log_message("handshake rejected from %s: %s", self.client_address[0], e)
            return
        super().handle()

    def reply(self, code, body):
        data = (json.dumps(body) + "\n").encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path != "/balance":
            return self.reply(404, {"error": "not found"})
        conf = self.server.conf
        peer = self.request.getpeercert()
        ident = identity(conf, peer, self.headers)
        if not ident:
            return self.reply(401, {"error": "no caller identity"})
        if not allowed(conf, ident):
            return self.reply(403, {"error": f"caller {ident} is not allowed"})
        return self.reply(200, {"caller": ident, "balance": "1042.17"})

    def log_message(self, fmt, *args):
        sys.stderr.write("ledger: " + (fmt % args) + "\n")


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def get_request(self):
        sock, addr = self.socket.accept()
        sock.settimeout(10)
        return self.ctx.wrap_socket(sock, server_side=True, do_handshake_on_connect=False), addr


def main():
    conf = load_conf(CONF_PATH)
    host, port = conf["listen"].rsplit(":", 1)
    if host not in ("127.0.0.1", "localhost"):
        sys.exit("ledger: listen on 127.0.0.1 only")
    srv = Server((host, int(port)), Handler)
    srv.conf = conf
    srv.ctx = tls_context(conf)
    sys.stderr.write(f"ledger: listening on {conf['listen']} (client_auth={conf['client_auth']}, "
                     f"authorize={conf['authorize']['mode']})\n")
    srv.serve_forever()


if __name__ == "__main__":
    main()
