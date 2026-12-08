"""notes-api: stores notes in SQLite under $NOTES_DIR. Port 8080.

GET /healthz, GET /notes (JSON list), POST /notes (body = the note text).
"""
import http.server
import json
import os
import signal
import sqlite3
import sys

NOTES_DIR = os.environ.get("NOTES_DIR", "/var/lib/notes")
DB = os.path.join(NOTES_DIR, "notes.db")


def db():
    conn = sqlite3.connect(DB)
    conn.execute("CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
    return conn


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, code, obj):
        body = (json.dumps(obj) + "\n").encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/healthz":
            return self.reply(200, {"ok": True})
        if self.path == "/notes":
            with db() as conn:
                rows = conn.execute("SELECT id, body FROM notes ORDER BY id").fetchall()
            return self.reply(200, [{"id": i, "body": b} for i, b in rows])
        self.reply(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/notes":
            return self.reply(404, {"error": "not found"})
        n = int(self.headers.get("Content-Length") or 0)
        text = self.rfile.read(n).decode("utf-8", "replace").strip()
        if not text:
            return self.reply(400, {"error": "empty note"})
        with db() as conn:
            cur = conn.execute("INSERT INTO notes (body) VALUES (?)", (text,))
        self.reply(201, {"id": cur.lastrowid})

    def log_message(self, *args):
        pass


def main():
    # A pid file, the way the old init scripts expected it.
    with open("/tmp/notes-api.pid", "w") as f:
        f.write(str(os.getpid()))
    db().close()
    print(f"notes-api: data in {DB}, listening on :8080", flush=True)
    server = http.server.ThreadingHTTPServer(("0.0.0.0", 8080), Handler)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    server.serve_forever()


if __name__ == "__main__":
    main()
