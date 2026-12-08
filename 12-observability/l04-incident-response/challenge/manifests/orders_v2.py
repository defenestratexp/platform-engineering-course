# orders v2: GET /orders?item=<sku> -> the item's price from the pricing service, plus sales tax.
import json
import os
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlparse

VERSION = 2
TAX_RATE = 0.0825
PRICING_URL = os.environ.get("PRICING_URL", "http://pricing:8080")


def log(level, msg, **kw):
    print(json.dumps({"level": level, "msg": msg, "version": VERSION, **kw}), flush=True)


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
        if url.path != "/orders":
            return self.reply(404, {"error": "not found"})
        item = parse_qs(url.query).get("item", ["unknown"])[0]
        try:
            with urllib.request.urlopen(f"{PRICING_URL}/price?item={quote(item)}", timeout=2) as r:
                price = json.load(r)
        except Exception as e:
            log("error", "pricing call failed", pricing_url=PRICING_URL, error=str(e))
            return self.reply(503, {"error": "pricing unavailable"})
        tax = round(price["price_cents"] * TAX_RATE)
        self.reply(200, {"version": VERSION, "item": item, "price_cents": price["price_cents"],
                         "tax_cents": tax, "total_cents": price["price_cents"] + tax,
                         "priced_by": price["host"]})

    def log_message(self, *args):
        pass


log("info", "listening", port=8080, pricing_url=PRICING_URL)
ThreadingHTTPServer(("", 8080), Handler).serve_forever()
