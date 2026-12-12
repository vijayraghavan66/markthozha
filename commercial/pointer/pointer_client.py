"""Controller for the native Thozha Pointer overlay.

Copyright (c) 2026 Vijay Raghavan P. Original work; standard library only,
no Mark LVIII or Qt code, so it is usable from the commercial edition.

The overlay is a pure renderer. This client owns timing: `move()` returns
immediately (visuals never delay execution); `wait_arrived()` is opt-in for
guidance flows that want the cursor to land before speaking.
"""
from __future__ import annotations

import json
import queue
import subprocess
import threading
from pathlib import Path

BINARY = Path(__file__).parent / ".build" / "release" / "ThozhaPointer"


class PointerClient:
    def __init__(self, binary: Path = BINARY):
        self._p = subprocess.Popen([str(binary)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   text=True, bufsize=1)
        self._events: "queue.Queue[dict]" = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.wait_for("ready", 10)

    def _read(self):
        for line in self._p.stdout:
            try:
                self._events.put(json.loads(line))
            except ValueError:
                pass

    def send(self, **cmd):
        self._p.stdin.write(json.dumps(cmd) + "\n")
        self._p.stdin.flush()

    def wait_for(self, event: str, timeout: float) -> dict | None:
        try:
            while True:
                e = self._events.get(timeout=timeout)
                if e.get("event") == event:
                    return e
        except queue.Empty:
            return None

    # Convenience API (global top-left points, i.e. AXPosition/AXSize)
    def move(self, x, y, mode="guide"): self.send(cmd="move", x=x, y=y, mode=mode)
    def highlight(self, x, y, w, h, radius=8): self.send(cmd="highlight", x=x, y=y, w=w, h=h, radius=radius)
    def guide(self, text, title="", kind="guide"): self.send(cmd="guide", text=text, title=title, kind=kind)
    def click(self): self.send(cmd="click")
    def clear(self): self.send(cmd="clear")
    def configure(self, **kw): self.send(cmd="config", **kw)
    def wait_arrived(self, timeout=3.0): return self.wait_for("arrived", timeout)

    def close(self) -> dict | None:
        self.send(cmd="quit")
        stats = self.wait_for("stats", 5)
        self._p.wait(5)
        return stats
