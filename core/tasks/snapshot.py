"""Authoritative, bounded task snapshot for the notch island.

Read straight from the task store (the same source the engine runs from), so
the island never depends on a live Gemini session, and never guesses state:

* ``running``  - the engine is executing it right now.
* ``queued``   - accepted/scheduled, not started.
* ``waiting``  - waiting on dependencies, child agents or quota.
* ``done`` / ``failed`` / ``cancelled`` - finished.

Only running tasks count as active agents.  Nothing here is invented: no
percentages, no synthetic agents.
"""
from __future__ import annotations

import time

_STATUS = {
    "running": "running",
    "queued": "queued", "scheduled": "queued",
    "waiting_dependency": "waiting", "waiting_children": "waiting",
    "waiting_quota": "waiting",
    "done": "done", "failed": "failed", "cancelled": "cancelled",
}
ACTIVE = ("running", "queued", "waiting")
RECENT_FINISHED_S = 3600
MAX_ROWS = 40


def _clip(text, n: int) -> str:
    return " ".join(str(text or "").split())[:n]


def island_snapshot(engine, detail_id: str = "", now: float | None = None) -> list[dict]:
    now = time.time() if now is None else now
    try:
        tasks = engine.list(MAX_ROWS)
    except Exception:
        return []
    rows: list[dict] = []
    for t in tasks:
        status = _STATUS.get(str(t.get("status") or ""), "")
        if not status:
            continue
        finished = float(t.get("finished") or 0)
        if status not in ACTIVE and (not finished or now - finished > RECENT_FINISHED_S):
            continue
        events = [e for e in (t.get("events") or []) if e.get("text")]
        last = events[-1] if events else {}
        row = {
            "id": str(t.get("id") or ""),
            "parent": str(t.get("parent_task_id") or ""),
            "role": str(t.get("agent") or ""),
            "title": _clip(t.get("title"), 80),
            "status": status,
            "stage": _clip(last.get("text"), 90),
            "started": float(t.get("started") or 0),
            "finished": finished,
            "conversation_id": str(t.get("conversation_id") or ""),
            "depends_on": list(t.get("depends_on") or [])[:3],
            "children": [str(c) for c in (t.get("children") or [])][:8],
            "events": [{"t": float(e.get("t") or 0), "kind": str(e.get("kind") or ""),
                        "text": _clip(e.get("text"), 120)} for e in events[-6:]],
            "result": "", "error": "", "artifacts": [],
        }
        if status not in ACTIVE or row["id"] == detail_id:
            row["result"] = str(t.get("result") or "").strip()[:700]
            row["error"] = _clip(t.get("error"), 300)
        if row["id"] and row["id"] == detail_id:
            try:
                row["artifacts"] = list(engine._workspace_artifacts(row["id"], 8))
            except Exception:
                row["artifacts"] = []
        if row["id"]:
            rows.append(row)
    return rows
