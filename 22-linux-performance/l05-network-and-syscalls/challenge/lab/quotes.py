"""quotes: HTTP on :8080. GET /quote?sku=X asks a pricing upstream for the price. The
upstreams are tried in the order configured in /etc/quotes/quotes.ini, re-read whenever the
file changes; the first that answers wins."""
import configparser
import json
import os
import socket
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONF = "/etc/quotes/quotes.ini"
with open("/proc/self/comm", "w") as f:
    f.write("quotes")
_cache = {"mtime": None, "ups": [], "timeout": 1.0}


def config():
    try:
        m = os.stat(CONF).st_mtime
    except OSError:
        return _cache
    if m != _cache["mtime"]:
        cp = configparser.ConfigParser()
        cp.read(CONF)
        ups = []
        for item in cp.get("pricing", "upstreams", fallback="").split(","):
            host, _, port = item.strip().rpartition(":")
            if host and port.isdigit():
                ups.append((host, int(port)))
        _cache.update(mtime=m, ups=ups,
                      timeout=cp.getint("pricing", "connect_timeout_ms", fallback=1000) / 1000)
    return _cache


def ask(host, port, sku, timeout):
    s = socket.create_connection((host, port), timeout=timeout)
    try:
        s.settimeout(2)
        s.sendall(f"PRICE {sku}\n".encode())
        return s.makefile().readline().strip()
    finally:
        s.close()


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path != "/quote":
            self.send_error(404)
            return
        sku = urllib.parse.parse_qs(u.query).get("sku", ["0"])[0]
        c = config()
        for host, port in c["ups"]:
            try:
                price = ask(host, port, sku, c["timeout"])
                body = json.dumps({"sku": sku, "price": price}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            except OSError:
                continue
        self.send_error(502, "no pricing upstream answered")

    def log_message(self, *a):
        pass


ThreadingHTTPServer(("0.0.0.0", 8080), H).serve_forever()
