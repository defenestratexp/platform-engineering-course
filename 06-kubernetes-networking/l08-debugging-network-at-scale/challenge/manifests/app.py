"""The m06-l08 apps, in one file.

  python3 app.py serve       HTTP server on $BIND_ADDR:$PORT, answers as $APP_NAME
  python3 app.py storefront  calls $CATALOG_URL every 5s and logs the outcome
"""
import http.server
import os
import sys
import time
import urllib.request


def serve():
    name = os.environ.get("APP_NAME", "app")
    bind = os.environ.get("BIND_ADDR", "0.0.0.0")
    port = int(os.environ.get("PORT", "8080"))

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            body = f'{{"service": "{name}", "path": "{self.path}", "items": 42}}\n'.encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    srv = http.server.ThreadingHTTPServer((bind, port), Handler)
    print(f"{name}: serving on {bind}:{port}", flush=True)
    srv.serve_forever()


def storefront():
    url = os.environ.get("CATALOG_URL", "http://catalog/products")
    while True:
        start = time.monotonic()
        try:
            with urllib.request.urlopen(url, timeout=4) as r:
                outcome = f"HTTP {r.status}"
        except Exception as e:
            outcome = f"ERROR catalog unavailable ({type(e).__name__})"
        ms = int((time.monotonic() - start) * 1000)
        print(f"{time.strftime('%H:%M:%S')} GET {url} -> {outcome} in {ms}ms", flush=True)
        time.sleep(5)


if __name__ == "__main__":
    {"serve": serve, "storefront": storefront}.get(sys.argv[1] if len(sys.argv) > 1 else "", lambda: sys.exit(__doc__))()
