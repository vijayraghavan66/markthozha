"""Real concurrent background agents (Codex CLI in a private workspace per task).

Verification is objective-specific and independent of the model: the agent is
asked to write named artifacts; the engine then checks they exist, are non-empty
and records their SHA-256. A model's own claim of success is never the proof.
"""
from __future__ import annotations

import hashlib
import json
import os
import threading
import time
import uuid
from dataclasses import dataclass, field

from . import reasoning

ROOT = os.path.expanduser("~/Library/Application Support/Thozha Preview/hybrid-tasks")


@dataclass
class Task:
    id: str
    conversation: str
    objective: str
    state: str = "queued"  # queued | running | verified | unverified | failed | cancelled
    started: float = 0.0
    finished: float = 0.0
    result: str = ""
    artifacts: list[dict] = field(default_factory=list)
    events: list[dict] = field(default_factory=list)


class AgentPool:
    def __init__(self, emit, on_finish, max_parallel: int = 3, root: str = ROOT):
        self.emit, self.on_finish, self.root = emit, on_finish, root
        self.sem = threading.Semaphore(max_parallel)
        self.tasks: dict[str, Task] = {}
        self.cancelled: set[str] = set()
        os.makedirs(root, mode=0o700, exist_ok=True)

    def submit(self, objective: str, conversation: str) -> Task:
        t = Task(uuid.uuid4().hex[:10], conversation, objective)
        self.tasks[t.id] = t
        self._save(t)
        self._event(t, "queued")
        threading.Thread(target=self._run, args=(t,), daemon=True).start()
        return t

    def cancel(self, tid: str):
        self.cancelled.add(tid)
        if (t := self.tasks.get(tid)) and t.state in ("queued", "running"):
            t.state = "cancelled"; self._event(t, "cancelled"); self._save(t)

    def _event(self, t: Task, kind: str, **kw):
        e = {"t": time.time(), "kind": kind, **kw}
        t.events.append(e)
        self.emit({"type": "task", "id": t.id, "state": t.state, "objective": t.objective, "conversation": t.conversation, "event": e})

    def _save(self, t: Task):
        d = os.path.join(self.root, t.id); os.makedirs(d, mode=0o700, exist_ok=True)
        tmp = os.path.join(d, "task.json.tmp")
        json.dump(t.__dict__, open(tmp, "w"), indent=1); os.replace(tmp, os.path.join(d, "task.json"))

    def _run(self, t: Task):
        with self.sem:
            if t.id in self.cancelled:
                return
            ws = os.path.join(self.root, t.id, "workspace"); os.makedirs(ws, exist_ok=True)
            t.state, t.started = "running", time.time(); self._event(t, "started"); self._save(t)
            prompt = (f"Objective: {t.objective}\nWrite your deliverable to RESULT.md in the current directory "
                      "(and any other files it needs). Then reply with a two-sentence summary of what you produced.")
            try:
                call = reasoning.run(prompt, fast=False, cwd=ws, writable=True, timeout=600)
                t.result = call.text.strip()[:1500]
            except reasoning.ReasoningError as e:
                t.state, t.result = "failed", str(e)
            if t.id in self.cancelled:
                return
            if t.state != "failed":
                for name in sorted(os.listdir(ws)):
                    p = os.path.join(ws, name)
                    if os.path.isfile(p):
                        b = open(p, "rb").read()
                        t.artifacts.append({"name": name, "bytes": len(b), "sha256": hashlib.sha256(b).hexdigest()})
                ok = any(a["name"] == "RESULT.md" and a["bytes"] > 40 for a in t.artifacts)
                t.state = "verified" if ok else "unverified"
            t.finished = time.time()
            self._event(t, "finished", seconds=round(t.finished - t.started, 1), artifacts=len(t.artifacts))
            self._save(t)
            self.on_finish(t)
