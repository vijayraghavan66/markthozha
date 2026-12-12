"""Engine entry point and IPC.

Transport: JSON lines over the stdin/stdout pipes of a child process spawned by
the signed Swift app. Pipes are private to the parent; no port or socket is
exposed. Secrets (Gemini key) arrive in the first `configure` message, never via
argv or the environment, and are never echoed or logged.

Requests  (Swift → engine): {"id", "op", ...}
Responses (engine → Swift): {"id", "ok", "result"|"error"}
Events    (engine → Swift): {"event": {...}}   pointer / level / voice_state / task / transcript
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
import threading
import time

from . import ax, screen
from .agents import AgentPool
from .desktop import DesktopAgent
from .pointer import Pointer

_out_lock = threading.Lock()


def _write(obj):
    line = json.dumps(obj, ensure_ascii=False, default=str)
    with _out_lock:
        sys.stdout.write(line + "\n"); sys.stdout.flush()


def emit(event: dict):
    if event.get("type") == "level":  # throttle level events to ~30 Hz
        now = time.monotonic()
        if now - emit.__dict__.get("last", 0) < 0.033:
            return
        emit.last = now
    _write({"event": event})


URL_LIKE = re.compile(r"\b([a-z0-9-]+\.)+(com|org|net|io|dev|in|co|ai|app|edu|gov)(/\S*)?\b", re.I)
SITES = {"youtube": "https://www.youtube.com", "google": "https://www.google.com", "github": "https://github.com",
         "gmail": "https://mail.google.com", "wikipedia": "https://www.wikipedia.org"}
BROWSERS = {"safari": "Safari", "chrome": "Google Chrome", "arc": "Arc", "edge": "Microsoft Edge", "brave": "Brave Browser", "firefox": "Firefox"}


def local_intent(objective: str):
    """Deterministic fast tier: open app / open URL in a browser. Returns a result dict or None."""
    o = objective.strip().lower().rstrip(".")
    m = re.match(r"^(?:please\s+)?open\s+(.+?)(?:\s+(?:and\s+)?(?:go to|navigate to|open)\s+(.+))?$", o)
    if not m:
        return None
    first, dest = m.group(1).strip(), (m.group(2) or "").strip()
    browser = BROWSERS.get(first.split(" in ")[-1].strip()) if " in " in first else BROWSERS.get(first)
    if " in " in first and not dest:
        dest, browser = first.split(" in ")[0].strip(), BROWSERS.get(first.split(" in ")[-1].strip())
    url = None
    if dest:
        key = dest.removeprefix("the ").split()[0]
        url = SITES.get(key) or (("https://" + URL_LIKE.search(dest).group(0)) if URL_LIKE.search(dest) else None)
        if not url:
            return None
    t0 = time.perf_counter()
    if url:
        args = ["open", "-a", browser, url] if browser else ["open", url]
        r = subprocess.run(args, capture_output=True, text=True)
        if r.returncode:
            return {"state": "failed", "message": r.stderr.strip(), "planner_calls": 0}
        verified = _verify_browser_url(browser or "Safari", url)
        return {"state": "verified" if verified else "unverified", "message": f"Opened {url}" + (f" in {browser}" if browser else ""),
                "planner_calls": 0, "total_s": round(time.perf_counter() - t0, 3)}
    if first in ("calculator", "textedit", "finder", "notes", "calendar") or ax.resolve_app_path(first):
        if re.search(r"\b(and|then)\b", first):
            return None
        try:
            app = ax.launch(first, need_window=False)
        except ax.ObservationError as e:
            return {"state": "failed", "message": str(e), "planner_calls": 0}
        return {"state": "verified" if app.isFinishedLaunching() else "unverified", "message": f"Opened {app.localizedName()}",
                "planner_calls": 0, "total_s": round(time.perf_counter() - t0, 3)}
    return None


def _verify_browser_url(browser: str, url: str) -> bool:
    host = re.sub(r"^https?://(www\.)?", "", url).split("/")[0]
    script = (f'tell application "{browser}" to get URL of current tab of front window' if browser == "Safari"
              else f'tell application "{browser}" to get URL of active tab of front window')
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline:
        r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=3)
        if host in r.stdout:
            return True
        if "-1743" in r.stderr:  # Automation not authorized: be explicit, never pretend
            return False
        time.sleep(0.15)
    return False


class Engine:
    def __init__(self):
        self.pointer = Pointer(sink=emit)
        self.desktop = DesktopAgent(pointer=self.pointer, emit=emit)
        self.agents = AgentPool(emit=emit, on_finish=self._agent_done)
        self.voice = None
        self.conversation = "default"

    def _agent_done(self, t):
        msg = f"Background task “{t.objective}” {t.state}: {t.result[:400]}"
        if self.voice and t.conversation == self.conversation:
            self.voice.notify(msg)

    def objective(self, text: str, app: str | None = None, conversation: str | None = None) -> dict:
        conv = conversation or self.conversation
        if not app and (fast := local_intent(text)):
            fast["path"] = "local"
            self.desktop.history.setdefault(conv, []).append({"objective": text, "app": fast["message"].split(" in ")[-1], "state": fast["state"]})
            emit({"type": "result", **fast})
            return fast
        if not app:
            m = re.search(r"\b(?:in|on|open)\s+([A-Z][\w ]+?)(?:\s+(?:and|,|then)\b|$)", text)
            app = m.group(1).strip() if m and ax.resolve_app_path(m.group(1).strip()) else None
        r = self.desktop.run(text, app, conv).public()
        r["path"] = "planned"
        return r

    def tool(self, name: str, args: dict):
        try:
            if name == "computer_task":
                r = self.objective(args.get("objective", ""), args.get("app") or None)
                return {"state": r["state"], "message": r["message"]}
            if name == "screen_status":
                return screen.capabilities()
            if name == "look_at_screen":
                return self.look(args.get("question", "What is on the screen?"))
            if name == "background_task":
                t = self.agents.submit(args.get("objective", ""), self.conversation)
                return {"state": "started", "task_id": t.id}
        except Exception as e:  # report, never crash the voice loop
            return {"state": "failed", "message": f"{type(e).__name__}: {e}"}
        return {"state": "failed", "message": f"unknown tool {name}"}

    def look(self, question: str) -> dict:
        import os
        from . import reasoning
        path = screen.capture_png()
        try:
            c = reasoning.run(f"Answer briefly from the attached screenshot. Question: {question}", images=[path])
            return {"answer": c.text.strip(), "seconds": round(c.seconds, 1)}
        finally:
            os.remove(path)

    def handle(self, req: dict):
        op = req.get("op")
        if op == "configure":
            self.conversation = req.get("conversation", self.conversation)
            key = req.get("gemini_key")
            if key and req.get("voice", True):
                from .voice import VoiceSession
                if self.voice:
                    self.voice.stop()
                self.voice = VoiceSession(key, self.tool, emit, name=req.get("name", "Thozha"),
                                          voice=req.get("voice_name", "Puck"), instructions=req.get("instructions", ""))
                self.voice.start()
            return {"voice": bool(self.voice)}
        if op == "voice_stop":
            if self.voice:
                self.voice.stop(); self.voice = None
            return {}
        if op == "say":
            if not self.voice:
                raise RuntimeError("voice is off")
            self.voice.send_text(req["text"]); return {}
        if op == "objective":
            return self.objective(req["text"], req.get("app"), req.get("conversation"))
        if op == "screen_status":
            return screen.capabilities()
        if op == "look":
            return self.look(req.get("question", ""))
        if op == "background":
            t = self.agents.submit(req["objective"], req.get("conversation", self.conversation)); return {"task_id": t.id}
        if op == "cancel":
            self.agents.cancel(req["task_id"]); return {}
        if op == "voice_stats":
            v = self.voice
            return {"stats": v.stats, "latencies_s": [round(x, 3) for x in v.latencies]} if v else {"stats": None}
        if op == "ping":
            return {"pong": True, "accessibility": ax.trusted()}
        raise ValueError(f"unknown op {op!r}")


def main():
    eng = Engine()
    emit({"type": "ready", "pid": __import__("os").getpid()})
    for line in sys.stdin:
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        def work(req=req):
            try:
                _write({"id": req.get("id"), "ok": True, "result": eng.handle(req)})
            except Exception as e:
                _write({"id": req.get("id"), "ok": False, "error": f"{type(e).__name__}: {e}"})
        threading.Thread(target=work, daemon=True).start()  # objectives never block voice or other requests


if __name__ == "__main__":
    main()
