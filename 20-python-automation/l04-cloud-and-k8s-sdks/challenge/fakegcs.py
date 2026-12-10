#!/usr/bin/env python3
"""A tiny local stand-in for the Cloud Storage JSON API, for the m20 l04 challenge.

    python3 fakegcs.py --port 18340

Point the real google-cloud-storage client at it with
STORAGE_EMULATOR_HOST=http://127.0.0.1:18340 (the client then uses anonymous credentials).
Listens on 127.0.0.1 only. Standard library only. It implements just what the challenge
needs:

    GET   /storage/v1/b?project=P[&maxResults=N][&pageToken=T]   list buckets (at most 3 a page)
    GET   /storage/v1/b/NAME                                     one bucket
    PATCH /storage/v1/b/NAME[?ifMetagenerationMatch=N]           change labels (merged; a null
                                                                 value deletes a label)

Like the real service, a PATCH with ifMetagenerationMatch that doesn't match the bucket's
current metageneration gets 412 Precondition Failed. The first PATCH of
`shop-search-index` after a reset answers 503, like a real transient error.

Admin API (used by verify.sh; you can use it too):

    POST /_admin/reset    restore the buckets and clear the request log
    GET  /_admin/log      the API requests seen since the last reset, as JSON
    GET  /_admin/state    every bucket's labels and metageneration
"""

from __future__ import annotations

import argparse
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

PROJECT = "demo-project"
PAGE = 3

SEED = {
    "shop-checkout-assets": {"app": "checkout", "env": "prod"},
    "shop-search-index": {"app": "search-api", "env": "prod"},
    "shop-web-static": {"app": "web", "env": "prod", "owner": "web-team"},
    "shop-legacy-dumps": {"app": "legacy-cron"},
    "shop-tmp": {},
    "platform-logs-archive": {"app": "svc-01", "env": "prod"},
    "platform-tf-state": {"app": "svc-02"},
    "platform-build-cache": {"app": "svc-03", "env": "ci"},
}
OTHER_PROJECT = {"other-team-bucket": {"app": "checkout"}}


class Store:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.reset()

    def reset(self) -> None:
        self.buckets: dict[str, dict] = {}
        for project, seed in ((PROJECT, SEED), ("other-project", OTHER_PROJECT)):
            for name, labels in seed.items():
                self.buckets[name] = {"project": project, "labels": dict(labels), "metageneration": 1}
        self.log: list[dict] = []
        self.patch_attempts: dict[str, int] = {}


STORE = Store()


def resource(name: str, b: dict) -> dict:
    r = {
        "kind": "storage#bucket",
        "id": name,
        "name": name,
        "selfLink": f"http://127.0.0.1/storage/v1/b/{name}",
        "projectNumber": "123456789012",
        "metageneration": str(b["metageneration"]),
        "location": "US-CENTRAL1",
        "storageClass": "STANDARD",
        "etag": f"CA{b['metageneration']}=",
        "timeCreated": "2026-01-05T10:00:00.000Z",
        "updated": "2026-01-05T10:00:00.000Z",
    }
    if b["labels"]:
        r["labels"] = dict(b["labels"])
    return r


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args: object) -> None:
        pass

    def reply(self, code: int, body: object) -> None:
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=UTF-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def error(self, code: int, msg: str) -> None:
        self.reply(code, {"error": {"code": code, "message": msg, "errors": [{"message": msg, "reason": "fake"}]}})

    def body(self) -> object:
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        return json.loads(raw) if raw else None

    def record(self, method: str, u, q: dict, body: object = None) -> None:
        with STORE.lock:
            STORE.log.append({"method": method, "path": unquote(u.path), "query": {k: v[0] for k, v in q.items()},
                              "body": body})

    def do_POST(self) -> None:
        u = urlparse(self.path)
        if u.path == "/_admin/reset":
            with STORE.lock:
                STORE.reset()
            return self.reply(200, {"ok": True})
        self.error(404, "not found")

    def do_GET(self) -> None:
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if u.path == "/_admin/log":
            with STORE.lock:
                return self.reply(200, {"requests": list(STORE.log)})
        if u.path == "/_admin/state":
            with STORE.lock:
                return self.reply(200, {n: {"labels": b["labels"], "metageneration": b["metageneration"]}
                                        for n, b in STORE.buckets.items()})
        self.record("GET", u, q)
        if u.path == "/storage/v1/b":
            project = q.get("project", [""])[0]
            if not project:
                return self.error(400, "Required parameter: project")
            try:
                size = min(PAGE, int(q.get("maxResults", [str(PAGE)])[0]))
            except ValueError:
                return self.error(400, "Invalid maxResults")
            start = int(q.get("pageToken", ["0"])[0] or 0)
            with STORE.lock:
                names = sorted(n for n, b in STORE.buckets.items() if b["project"] == project)
                items = [resource(n, STORE.buckets[n]) for n in names[start:start + size]]
            body: dict = {"kind": "storage#buckets", "items": items}
            if start + size < len(names):
                body["nextPageToken"] = str(start + size)
            return self.reply(200, body)
        if u.path.startswith("/storage/v1/b/"):
            name = unquote(u.path[len("/storage/v1/b/"):])
            with STORE.lock:
                b = STORE.buckets.get(name)
                if b is None:
                    return self.error(404, "The specified bucket does not exist.")
                return self.reply(200, resource(name, b))
        self.error(404, "not found")

    def do_PATCH(self) -> None:
        u = urlparse(self.path)
        q = parse_qs(u.query)
        try:
            body = self.body()
        except ValueError:
            return self.error(400, "Invalid JSON payload")
        self.record("PATCH", u, q, body)
        if not u.path.startswith("/storage/v1/b/"):
            return self.error(404, "not found")
        name = unquote(u.path[len("/storage/v1/b/"):])
        with STORE.lock:
            b = STORE.buckets.get(name)
            if b is None:
                return self.error(404, "The specified bucket does not exist.")
            n = STORE.patch_attempts.get(name, 0)
            STORE.patch_attempts[name] = n + 1
            if name == "shop-search-index" and n == 0:
                return self.error(503, "Backend Error")
            if "ifMetagenerationMatch" in q and q["ifMetagenerationMatch"][0] != str(b["metageneration"]):
                return self.error(412, "At least one of the pre-conditions you specified did not hold.")
            if not isinstance(body, dict):
                return self.error(400, "Invalid payload")
            labels = body.get("labels")
            if labels is not None:
                if not isinstance(labels, dict):
                    return self.error(400, "Invalid labels")
                for k, v in labels.items():
                    if v is None:
                        b["labels"].pop(k, None)
                    else:
                        b["labels"][k] = str(v)
            b["metageneration"] += 1
            return self.reply(200, resource(name, b))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=18340)
    a = ap.parse_args()
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    srv.daemon_threads = True
    srv.serve_forever()


if __name__ == "__main__":
    main()
