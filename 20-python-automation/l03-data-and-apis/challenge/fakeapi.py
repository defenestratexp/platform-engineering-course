#!/usr/bin/env python3
"""A local stand-in for the inventory API, for the m20 l03 challenge.

    python3 fakeapi.py --port 18320 --token-file .run/token

Listens on 127.0.0.1 only. Standard library only.

Public API (what your tool talks to):

    GET /v1/instances?page_size=N&page_token=T
        Authorization: Bearer <token>        (the token is in the --token-file)
        200 {"items": [...], "next_page_token": "..." | null}
        page_size: 1-50, default 10. A page can hold fewer items than page_size and still
        not be the last one: only a missing or null next_page_token ends the list.
        Errors: 400 bad parameters, 401 bad or missing token, 404 unknown page token,
        429 too many requests (with Retry-After, in seconds), 503 temporarily unavailable.

Admin API (used by verify.sh; you can use it too):

    POST /_admin/scenario/NAME   reset the request log and switch to scenario NAME
    GET  /_admin/log             the requests seen since the last reset, as JSON

Scenarios decide which faults the API injects, by page number (0 = first page) and attempt.
"default" is a typical bad day: a 503 on the second page and a 429 on the third.
"""

from __future__ import annotations

import argparse
import base64
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

ZONES = ["us-central1-a", "us-central1-b", "us-central1-c", "europe-west1-b"]
TEAMS = ["payments", "search", "web", "data"]


def make_items() -> list[dict]:
    items = []
    for i in range(1, 48):
        labels = {"owner": TEAMS[i % 4], "env": "prod" if i % 3 else "staging"}
        if i % 7 == 0:
            del labels["owner"]
        if i % 11 == 0:
            del labels["env"]
        if i % 5 == 0:
            labels["cost-center"] = f"cc-{100 + i}"
        items.append({
            "id": f"i-{i:04d}",
            "name": f"vm-{TEAMS[i % 4]}-{i:02d}",
            "zone": ZONES[(i * 7) % 4] if i % 9 else "asia-east1-a",
            "machine_type": "e2-standard-4" if i % 2 else "n2-standard-8",
            "labels": labels,
        })
    return items


ITEMS = make_items()

# page index -> list of faults for attempt 1, 2, ... (anything past the list is a normal answer)
SCENARIOS: dict[str, dict[int, list[str]]] = {
    "default": {1: ["503"], 2: ["429:1"]},
    "clean": {},
    "flaky": {1: ["503"], 2: ["429:2"], 4: ["502"]},
    "slow": {0: ["hang:10"], 3: ["503"]},
    "down": {1: ["503"] * 50},
    "client-error": {1: ["400"]},
}


class State:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.scenario = "default"
        self.attempts: dict[int, int] = {}
        self.log: list[dict] = []
        self.t0 = time.monotonic()

    def reset(self, name: str) -> None:
        with self.lock:
            self.scenario = name
            self.attempts = {}
            self.log = []
            self.t0 = time.monotonic()


STATE = State()
TOKEN = ""


def encode_token(offset: int) -> str:
    return base64.urlsafe_b64encode(f"offset={offset}".encode()).decode().rstrip("=")


def decode_token(tok: str) -> int | None:
    try:
        raw = base64.urlsafe_b64decode(tok + "=" * (-len(tok) % 4)).decode()
        key, _, val = raw.partition("=")
        if key != "offset":
            return None
        n = int(val)
        return n if 0 <= n < len(ITEMS) else None
    except Exception:
        return None


def page_bounds(offset: int, size: int) -> tuple[int, int]:
    """Which page number an offset is, and where it ends. Page 2 is always 3 items short."""
    idx, start = 0, 0
    while True:
        length = max(1, size - 3) if idx == 2 else size
        if offset < start + length or start + length >= len(ITEMS):
            return idx, min(start + length, len(ITEMS))
        start += length
        idx += 1


class Handler(BaseHTTPRequestHandler):
    server_version = "fake-inventory/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args: object) -> None:  # quiet
        pass

    def send_json(self, code: int, body: object, headers: dict[str, str] | None = None) -> None:
        data = json.dumps(body).encode()
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self) -> None:
        u = urlparse(self.path)
        if u.path.startswith("/_admin/scenario/"):
            name = u.path.rsplit("/", 1)[1]
            if name not in SCENARIOS:
                return self.send_json(404, {"error": f"unknown scenario {name}", "known": sorted(SCENARIOS)})
            STATE.reset(name)
            return self.send_json(200, {"scenario": name})
        self.send_json(404, {"error": "not found"})

    def do_GET(self) -> None:
        u = urlparse(self.path)
        if u.path == "/_admin/log":
            with STATE.lock:
                return self.send_json(200, {"scenario": STATE.scenario, "requests": list(STATE.log)})
        if u.path != "/v1/instances":
            return self.send_json(404, {"error": "not found"})

        q = parse_qs(u.query)
        auth = self.headers.get("Authorization", "")
        entry: dict = {"t": round(time.monotonic() - STATE.t0, 3), "query": {k: v[0] for k, v in q.items()},
                       "auth_ok": auth == f"Bearer {TOKEN}", "page": None, "status": None}

        def answer(code: int, body: object, headers: dict[str, str] | None = None) -> None:
            entry["status"] = code
            with STATE.lock:
                STATE.log.append(entry)
            self.send_json(code, body, headers)

        if not entry["auth_ok"]:
            return answer(401, {"error": "missing or invalid bearer token"})
        try:
            size = int(q.get("page_size", ["10"])[0])
        except ValueError:
            return answer(400, {"error": "page_size must be an integer"})
        if not 1 <= size <= 50:
            return answer(400, {"error": "page_size must be between 1 and 50"})
        offset = 0
        if "page_token" in q:
            o = decode_token(q["page_token"][0])
            if o is None:
                return answer(404, {"error": "unknown page_token"})
            offset = o
        idx, end = page_bounds(offset, size)
        entry["page"] = idx
        with STATE.lock:
            n = STATE.attempts.get(idx, 0)
            STATE.attempts[idx] = n + 1
            faults = SCENARIOS[STATE.scenario].get(idx, [])
        fault = faults[n] if n < len(faults) else ""
        if fault.startswith("hang:"):
            entry["status"] = "hang"
            with STATE.lock:
                STATE.log.append(entry)
            time.sleep(float(fault.split(":")[1]))
            return self.send_json(503, {"error": "upstream timeout"})
        if fault.startswith("429"):
            return answer(429, {"error": "rate limited"}, {"Retry-After": fault.split(":")[1]})
        if fault in ("502", "503"):
            return answer(int(fault), {"error": "temporarily unavailable"})
        if fault == "400":
            return answer(400, {"error": "invalid filter"})
        nxt = encode_token(end) if end < len(ITEMS) else None
        answer(200, {"items": ITEMS[offset:end], "next_page_token": nxt})


def main() -> None:
    global TOKEN
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=18320)
    ap.add_argument("--token-file", required=True)
    a = ap.parse_args()
    TOKEN = Path(a.token_file).read_text().strip()
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    srv.daemon_threads = True
    srv.serve_forever()


if __name__ == "__main__":
    main()
