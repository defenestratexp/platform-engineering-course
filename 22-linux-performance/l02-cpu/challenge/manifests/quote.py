"""quote: prices a basket. Each request does a fixed amount of CPU work (WORK_MS of CPU
time on one thread), then answers with how much CPU it used and which pod served it."""
import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

WORK_MS = float(os.environ.get("WORK_MS", "40"))
POD = os.environ.get("HOSTNAME", "?")


def price():
    start = time.thread_time()
    end = start + WORK_MS / 1000
    x = 0
    while time.thread_time() < end:
        x = (x * 31 + 7) % 1000003
    return (time.thread_time() - start) * 1000


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/healthz":
            body = b"ok"
        else:
            body = json.dumps({"cpu_ms": round(price(), 1), "pod": POD}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


ThreadingHTTPServer(("0.0.0.0", 8080), H).serve_forever()
