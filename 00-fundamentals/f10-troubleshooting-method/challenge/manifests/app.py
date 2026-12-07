"""quotes: serves the quote of the day from a ConfigMap, read through the Kubernetes API."""
import json
import os
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
STATE = {"quote": None}


def log(msg):
    print(time.strftime("%Y-%m-%dT%H:%M:%S"), msg, flush=True)


def load_settings():
    raw = os.environ.get("CACHE_TTL", "")
    try:
        ttl = int(raw)
    except ValueError:
        log(f"FATAL config: CACHE_TTL must be a whole number of seconds, got {raw!r}")
        sys.exit(1)
    if ttl <= 0:
        log(f"FATAL config: CACHE_TTL must be positive, got {ttl}")
        sys.exit(1)
    source = os.environ.get("QUOTE_CONFIGMAP", "")
    if not source:
        log("FATAL config: QUOTE_CONFIGMAP is not set")
        sys.exit(1)
    return ttl, source


def fetch_quote(namespace, name):
    with open(f"{SA_DIR}/token") as f:
        token = f.read().strip()
    ctx = ssl.create_default_context(cafile=f"{SA_DIR}/ca.crt")
    url = f"https://kubernetes.default.svc/api/v1/namespaces/{namespace}/configmaps/{name}"
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(req, context=ctx, timeout=5) as resp:
        return json.load(resp)["data"]["quote"]


def refresher(namespace, name, ttl):
    while True:
        try:
            STATE["quote"] = fetch_quote(namespace, name)
            log(f"loaded quote from configmap {namespace}/{name}")
            time.sleep(ttl)
            continue
        except urllib.error.HTTPError as e:
            try:
                detail = json.load(e).get("message", "")
            except Exception:
                detail = ""
            log(f"ERROR reading configmap {namespace}/{name}: HTTP {e.code} {e.reason}: {detail}")
        except Exception as e:  # network, missing key, bad JSON
            log(f"ERROR reading configmap {namespace}/{name}: {type(e).__name__}: {e}")
        time.sleep(5)


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        quote = STATE["quote"]
        if self.path == "/healthz":
            self._send(200 if quote else 503, "ok\n" if quote else "no quote loaded yet\n")
        elif self.path == "/":
            self._send(200 if quote else 503, quote if quote else "no quote loaded yet\n")
        else:
            self._send(404, "not found\n")

    def log_message(self, *args):
        pass


def main():
    ttl, source = load_settings()
    namespace = os.environ.get("POD_NAMESPACE", "default")
    log(f"quotes starting: source=configmap/{source} cache_ttl={ttl}s")
    threading.Thread(target=refresher, args=(namespace, source, ttl), daemon=True).start()
    ThreadingHTTPServer(("", 8080), Handler).serve_forever()


if __name__ == "__main__":
    main()
