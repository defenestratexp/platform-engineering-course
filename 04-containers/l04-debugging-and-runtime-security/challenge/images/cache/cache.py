"""A tiny stand-in cache: answers PING with PONG on the port in /etc/cache/cache.json."""
import json
import signal
import socketserver
import sys

with open("/etc/cache/cache.json") as f:
    PORT = json.load(f)["port"]


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        line = self.rfile.readline(64).strip()
        self.wfile.write(b"PONG\n" if line == b"PING" else b"ERR\n")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
print("cache: ready", flush=True)
Server(("0.0.0.0", PORT), Handler).serve_forever()
