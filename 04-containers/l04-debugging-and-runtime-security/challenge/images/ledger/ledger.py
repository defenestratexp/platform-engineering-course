"""ledger: serves account balances. Port 8080.

GET /healthz  the process is alive
GET /ready    200 only when the cache answers PING
GET /         a balance
Settings come from /etc/ledger/ledger.json; LEDGER_CACHE_ADDR (host:port) overrides the cache.
"""
import http.server
import json
import os
import signal
import socket
import sys
import threading
import time

with open("/etc/ledger/ledger.json") as f:
    CFG = json.load(f)
CACHE = os.environ.get("LEDGER_CACHE_ADDR") or CFG["cache"]


def journal():
    # Write-ahead journal. The rotation hook removes the file but this handle stays open,
    # so the space is never given back.
    f = open(CFG["journal"], "ab", buffering=0)
    try:
        os.unlink(CFG["journal"])
    except OSError:
        pass
    while True:
        f.write(b"J" * 16384)
        time.sleep(1)


def cache_ok():
    host, _, port = CACHE.rpartition(":")
    try:
        with socket.create_connection((host, int(port)), timeout=1) as s:
            s.sendall(b"PING\n")
            return s.recv(16).strip() == b"PONG"
    except (OSError, ValueError) as e:
        print(f"ledger: cache check failed: {type(e).__name__}", flush=True)
        return False


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, code, text):
        body = text.encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/healthz":
            return self.reply(200, "alive\n")
        if self.path == "/ready":
            return self.reply(200, "ready\n") if cache_ok() else self.reply(503, "not ready\n")
        if self.path == "/":
            return self.reply(200, json.dumps({"account": "ops-float", "balance": 1234567}) + "\n")
        self.reply(404, "not found\n")

    def log_message(self, *args):
        pass


def main():
    print("ledger: starting", flush=True)
    threading.Thread(target=journal, daemon=True).start()
    server = http.server.ThreadingHTTPServer(("0.0.0.0", 8080), Handler)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    print("ledger: listening on :8080", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
