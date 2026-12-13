#!/usr/bin/env python3
"""Loopback-only disposable fixture with independent, in-memory outcome checks."""
from __future__ import annotations

import argparse
import html
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

FIXTURE = Path(__file__).resolve().parents[1] / "fixtures" / "index.html"
MAX_BODY = 2048


def make_server(port: int = 18766) -> ThreadingHTTPServer:
    state: dict[str, Any] = {"state": "State: ready", "note": "", "revision": 0}
    state_lock = threading.Lock()

    class Handler(BaseHTTPRequestHandler):
        def _send(self, status: int, body: bytes, content_type: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

        def _json(self, status: int = 200) -> None:
            with state_lock:
                snapshot = dict(state)
            self._send(status, json.dumps(snapshot).encode(), "application/json; charset=utf-8")

        def do_GET(self) -> None:
            if self.path == "/api/state":
                self._json()
            elif self.path in ("/", "/index.html"):
                with state_lock:
                    current = html.escape(str(state["state"]))
                page = FIXTURE.read_text(encoding="utf-8").replace(
                    '<p id="state" role="status" data-fixture-state>State: ready</p>',
                    f'<p id="state" role="status" data-fixture-state>{current}</p>',
                )
                self._send(200, page.encode("utf-8"), "text/html; charset=utf-8")
            else:
                self._send(404, b"not found", "text/plain; charset=utf-8")

        def do_POST(self) -> None:
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                length = MAX_BODY + 1
            if length < 0 or length > MAX_BODY:
                self._send(413, b"request too large", "text/plain; charset=utf-8")
                return
            if self.path == "/api/toggle":
                with state_lock:
                    state["state"] = "State: advanced" if state["state"] == "State: ready" else "State: ready"
                    state["revision"] += 1
                self._json()
                return
            if self.path != "/api/note":
                self._send(404, b"not found", "text/plain; charset=utf-8")
                return
            try:
                payload = json.loads(self.rfile.read(length) or b"{}")
                note = payload.get("note") if isinstance(payload, dict) else None
                if not isinstance(note, str) or len(note) > 120:
                    raise ValueError("invalid note")
            except (json.JSONDecodeError, UnicodeDecodeError, ValueError):
                self._send(400, b"invalid note", "text/plain; charset=utf-8")
                return
            with state_lock:
                state["note"] = note
                state["state"] = f"State: {note}"
                state["revision"] += 1
            self._json()

        def log_message(self, fmt: str, *args: object) -> None:
            # Never log request bodies or page data.
            super().log_message(fmt, *args)

    return ThreadingHTTPServer(("127.0.0.1", port), Handler)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18766)
    args = parser.parse_args()
    server = make_server(args.port)
    print(f"Fixture listening at http://127.0.0.1:{server.server_port}/", flush=True)
    server.serve_forever()
