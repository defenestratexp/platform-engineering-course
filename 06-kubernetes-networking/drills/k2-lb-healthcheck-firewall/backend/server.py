"""catalog-web backend.

:8080  the application, what users reach through the load balancer
:8081  the management port; GET /healthz is 200 while this instance should take
       traffic, 503 while it is draining (the file /tmp/drain exists)
"""
import os
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NAME = os.environ.get("INSTANCE", "backend")


def reply(h, code, body):
    data = body.encode()
    h.send_response(code)
    h.send_header("Content-Type", "text/plain")
    h.send_header("Content-Length", str(len(data)))
    h.end_headers()
    h.wfile.write(data)


class App(BaseHTTPRequestHandler):
    def do_GET(self):
        reply(self, 200, f"catalog-web: served by {NAME}\n")

    def log_message(self, *a):
        pass


class Mgmt(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/healthz":
            return reply(self, 404, "not found\n")
        if os.path.exists("/tmp/drain"):
            return reply(self, 503, "draining\n")
        reply(self, 200, "ok\n")

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    mgmt = ThreadingHTTPServer(("0.0.0.0", 8081), Mgmt)
    threading.Thread(target=mgmt.serve_forever, daemon=True).start()
    print(f"{NAME}: app on :8080, management on :8081", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8080), App).serve_forever()
