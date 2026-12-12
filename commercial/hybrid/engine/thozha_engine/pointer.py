"""Client for the existing native ThozhaPointer helper (commercial/pointer, JSON lines on stdin).

Presentation only: every call is fire-and-forget and never blocks execution.
When the engine runs inside the Swift app, Swift owns the helper and the engine
emits `pointer` events over IPC instead (see server.py).
"""
from __future__ import annotations

import json
import subprocess
import threading


class Pointer:
    def __init__(self, binary: str | None = None, sink=None):
        self.binary, self.sink = binary, sink
        self.proc = None
        self.lock = threading.Lock()
        self.generation = 0

    def _send(self, cmd: dict):
        if self.sink:
            self.sink({"type": "pointer", "cmd": cmd}); return
        with self.lock:
            if not self.binary:
                return
            if self.proc is None or self.proc.poll() is not None:
                if cmd.get("cmd") == "hide":
                    return
                self.proc = subprocess.Popen([self.binary], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                self.proc.stdin.write((json.dumps(cmd) + "\n").encode()); self.proc.stdin.flush()
            except (BrokenPipeError, OSError):
                self.proc = None

    def point(self, frame, title="", text="", click=False, mode="execute"):
        self.generation += 1
        x, y, w, h = frame
        self._send({"cmd": "highlight", "x": x, "y": y, "w": w, "h": h, "radius": 7})
        self._send({"cmd": "move", "x": x + w / 2, "y": y + h / 2, "mode": mode})
        if text:
            self._send({"cmd": "guide", "title": title, "text": text, "kind": "execute" if mode == "execute" else "guide"})
        if click:
            self._send({"cmd": "click", "x": x + w / 2, "y": y + h / 2})

    def hide_after(self, seconds: float):
        g = self.generation
        def go():
            if g == self.generation:
                self._send({"cmd": "hide"})
        threading.Timer(seconds, go).start()

    def close(self):
        with self.lock:
            if self.proc and self.proc.poll() is None:
                self.proc.terminate()
