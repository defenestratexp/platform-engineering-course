# pricing: GET /price?item=<sku> -> {"item": ..., "price_cents": ..., "host": ...}
# Prices come from an in-memory cache that is filled at start-up; CACHE_MB sets its size.
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

CACHE_MB = int(os.environ.get("CACHE_MB", "16"))
HOST = socket.gethostname()

print(json.dumps({"level": "info", "msg": "warming price cache", "cache_mb": CACHE_MB}), flush=True)
cache = bytes([7]) * (CACHE_MB * 1024 * 1024)
print(json.dumps({"level": "info", "msg": "price cache ready", "cache_mb": CACHE_MB}), flush=True)


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/healthz":
            return self.reply(200, {"ok": True})
        if url.path == "/price":
            item = parse_qs(url.query).get("item", ["unknown"])[0]
            price = 500 + sum(item.encode()) % 2000 + cache[len(item) % len(cache)]
            return self.reply(200, {"item": item, "price_cents": price, "host": HOST})
        self.reply(404, {"error": "not found"})

    def log_message(self, *args):
        pass


print(json.dumps({"level": "info", "msg": "listening", "port": 8080}), flush=True)
ThreadingHTTPServer(("", 8080), Handler).serve_forever()
