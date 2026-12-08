"""notes-web: the front end. Talks to the API at $API_URL; writes exports to $EXPORT_DIR.

GET /healthz (200 only if the API answers), GET /notes, POST /notes,
POST /export (writes every note to a file in $EXPORT_DIR, returns its name).
"""
import http.server
import json
import os
import signal
import sys
import time
import urllib.error
import urllib.request

API = os.environ.get("API_URL", "http://notes-api:8080").rstrip("/")
EXPORT_DIR = os.environ.get("EXPORT_DIR", "/exports")


def api(method, path, data=None):
    req = urllib.request.Request(API + path, data=data, method=method)
    with urllib.request.urlopen(req, timeout=3) as r:
        return r.status, r.read()


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, code, body, ctype="application/json"):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def upstream(self, method, path, data=None):
        try:
            return api(method, path, data)
        except urllib.error.HTTPError as e:
            return e.code, e.read()
        except (urllib.error.URLError, OSError) as e:
            msg = f"cannot reach the API at {API}: {getattr(e, 'reason', e)}"
            print("notes-web: " + msg, flush=True)
            return 502, json.dumps({"error": msg}).encode()

    def do_GET(self):
        if self.path == "/healthz":
            code, _ = self.upstream("GET", "/healthz")
            return self.reply(200 if code == 200 else 503, "ok\n" if code == 200 else "api unreachable\n", "text/plain")
        if self.path == "/notes":
            return self.reply(*self.upstream("GET", "/notes"))
        self.reply(404, '{"error": "not found"}')

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        data = self.rfile.read(n)
        if self.path == "/notes":
            return self.reply(*self.upstream("POST", "/notes", data))
        if self.path == "/export":
            code, body = self.upstream("GET", "/notes")
            if code != 200:
                return self.reply(code, body)
            name = f"notes-{time.strftime('%Y%m%d-%H%M%S')}-{os.getpid()}-{time.monotonic_ns() % 100000}.txt"
            try:
                with open(os.path.join(EXPORT_DIR, name), "w") as f:
                    for note in json.loads(body):
                        f.write(f"{note['id']}\t{note['body']}\n")
            except OSError as e:
                print(f"notes-web: export failed: {e}", flush=True)
                return self.reply(500, json.dumps({"error": f"export failed: {e}"}))
            return self.reply(201, json.dumps({"file": name}))
        self.reply(404, '{"error": "not found"}')

    def log_message(self, *args):
        pass


def main():
    print(f"notes-web: API at {API}, exports to {EXPORT_DIR}, listening on :8000", flush=True)
    server = http.server.ThreadingHTTPServer(("0.0.0.0", 8000), Handler)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    server.serve_forever()


if __name__ == "__main__":
    main()
