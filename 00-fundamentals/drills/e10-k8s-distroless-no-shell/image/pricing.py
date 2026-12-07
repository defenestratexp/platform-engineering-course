"""pricing-svc: GET /price?sku=X -> price in the region's currency."""
import json, os, zlib
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

DEFAULTS = {"listen_port": 8081, "currency": "USD", "region": "default", "markup": 1.0}
cfg = dict(DEFAULTS)
try:
    with open(os.environ.get("PRICING_CONFIG", "/etc/pricing/config.json")) as f:
        cfg.update(json.load(f))
except OSError:
    pass


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        u = urlparse(self.path)
        if u.path != "/price":
            self.send_error(404)
            return
        sku = parse_qs(u.query).get("sku", ["NONE"])[0]
        base = 5 + zlib.crc32(sku.encode()) % 20000 / 100
        body = json.dumps({"sku": sku, "price": round(base * cfg["markup"], 2),
                           "currency": cfg["currency"], "region": cfg["region"]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


print("pricing-svc: started", flush=True)
ThreadingHTTPServer(("0.0.0.0", int(cfg["listen_port"])), H).serve_forever()
