"""login-web: the login page behind the load balancer.

Serves plain HTTP on :8000. Every request is written to stdout as an audit line.
Behaviour is set by /app/app.conf, read once at startup.
"""
import configparser
import ipaddress
import sys
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

conf = configparser.ConfigParser()
if not conf.read("/app/app.conf"):
    sys.exit("login-web: cannot read /app/app.conf")

FORCE_HTTPS = conf.getboolean("security", "force_https", fallback=True)
TRUSTED = [
    ipaddress.ip_network(x.strip(), strict=False)
    for x in conf.get("proxy", "trusted_proxies", fallback="").replace(",", " ").split()
]


def trusted(ip):
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return False
    return any(addr in net for net in TRUSTED)


class Handler(BaseHTTPRequestHandler):
    server_version = "login-web/1.4"

    def origin(self):
        """Return (scheme, client_ip) for this request."""
        peer = self.client_address[0]
        if not trusted(peer):
            return "http", peer
        scheme = (self.headers.get("X-Forwarded-Proto") or "http").split(",")[0].strip().lower()
        hops = [h.strip() for h in (self.headers.get("X-Forwarded-For") or "").split(",") if h.strip()]
        client = peer
        for hop in reversed(hops):          # walk back towards the client
            client = hop
            if not trusted(hop):
                break
        return scheme, client

    def do_GET(self):
        scheme, client = self.origin()
        path = self.path.split("?")[0]
        if FORCE_HTTPS and scheme != "https":
            self.send_response(301)
            self.send_header("Location", f"https://{self.headers.get('Host', 'localhost')}{self.path}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            status = 301
        elif path in ("/", "/login"):
            body = f"login-web: sign in\nyou are connecting from {client}\n".encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            status = 200
        else:
            self.send_error(404)
            status = 404
        ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        print(f'audit {ts} client={client} scheme={scheme} "GET {self.path}" {status}', flush=True)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    print(f"login-web listening on :8000 force_https={FORCE_HTTPS} "
          f"trusted_proxies={[str(n) for n in TRUSTED] or 'none'}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
