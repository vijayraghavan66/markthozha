"""Structured, redacted execution traces (Diagnostics Center backing store).

Each objective gets a trace id. Events are appended as JSON lines to
~/Library/Logs/Thozha/trace.jsonl (bounded: rotated at 2 MB, 3 files kept).
Only categories, tool names, intents, app names, short target labels,
outcome status and latency are written — never transcripts, field contents,
clipboard text, screenshots or credentials.
"""
from __future__ import annotations

import json
import os
import re
import threading
import time
import uuid
from pathlib import Path

LOG_DIR = Path(os.path.expanduser("~/Library/Logs/Thozha"))
TRACE = LOG_DIR / "trace.jsonl"
MAX_BYTES = 2_000_000
KEEP = 3
_lock = threading.Lock()
_SECRET = re.compile(r"(sk-[A-Za-z0-9_-]{8,}|AIza[0-9A-Za-z_-]{20,}|ghp_[A-Za-z0-9]{20,}|"
                     r"(?i:token|key|password|secret)\s*[:=]\s*\S+)")
STATUSES = ("planned", "executing", "dispatched", "verified", "unverified",
            "failed", "cancelled", "awaiting_authorization", "done", "ask")


def redact(value) -> str:
    s = str(value if value is not None else "")
    return _SECRET.sub("[redacted]", s)[:240]


def _rotate():
    try:
        if TRACE.exists() and TRACE.stat().st_size > MAX_BYTES:
            # keep trace.jsonl + trace.jsonl.1 .. .(KEEP-1)
            oldest = LOG_DIR / f"trace.jsonl.{KEEP - 1}"
            if oldest.exists():
                oldest.unlink()
            for i in range(KEEP - 2, 0, -1):
                src = LOG_DIR / f"trace.jsonl.{i}"
                if src.exists():
                    src.replace(LOG_DIR / f"trace.jsonl.{i + 1}")
            TRACE.replace(LOG_DIR / "trace.jsonl.1")
    except OSError:
        pass


def event(category: str, name: str, *, trace: str = "", status: str = "", **fields) -> None:
    rec = {"t": round(time.time(), 3), "cat": category, "ev": name}
    if trace:
        rec["trace"] = trace
    if status:
        rec["status"] = status
    for k, v in fields.items():
        if v is None or v == "":
            continue
        rec[k] = v if isinstance(v, (int, float, bool)) else redact(v)
    line = json.dumps(rec, ensure_ascii=False)
    with _lock:
        try:
            LOG_DIR.mkdir(parents=True, exist_ok=True)
            _rotate()
            with TRACE.open("a", encoding="utf-8") as f:
                f.write(line + "\n")
        except OSError:
            pass


def start(category: str, name: str, **fields) -> dict:
    tid = uuid.uuid4().hex[:12]
    event(category, name, trace=tid, status="executing", **fields)
    return {"id": tid, "cat": category, "name": name, "t0": time.monotonic()}


def _status_of(result: str) -> str:
    r = (result or "").lower()
    if r.startswith("cancel") or "cancelled by the user" in r:
        return "cancelled"
    m = re.search(r"status=(\w+)", r) or re.match(r"\s*\[?(\w+)", r)
    head = m.group(1) if m else ""
    if head == "unverified":
        return "unverified"
    if head in ("done", "ok", "success"):
        return "unverified" if "verified=false" in r.replace(" ", "") else "verified"
    if head in ("ask", "needs", "confirm"):
        return "ask"
    if "unverified" in r or "not verified" in r:
        return "unverified"
    return "failed" if head in ("failed", "error", "problem") or "failed" in r[:40] else "done"


def finish(trace: dict, result: str) -> None:
    if not trace:
        return
    ms = int((time.monotonic() - trace["t0"]) * 1000)
    event(trace["cat"], trace["name"] + ".result", trace=trace["id"],
          status=_status_of(result), latency_ms=ms, detail=str(result)[:200])


def recent(limit: int = 200, *, category: str = "", status: str = "", text: str = "") -> list[dict]:
    out: list[dict] = []
    try:
        lines = TRACE.read_text(encoding="utf-8").splitlines()[-4000:]
    except OSError:
        return out
    for ln in reversed(lines):
        try:
            rec = json.loads(ln)
        except ValueError:
            continue
        if category and rec.get("cat") != category:
            continue
        if status and rec.get("status") != status:
            continue
        if text and text.lower() not in ln.lower():
            continue
        out.append(rec)
        if len(out) >= limit:
            break
    return out


def recent_crashes(limit: int = 5) -> list[str]:
    d = Path(os.path.expanduser("~/Library/Logs/DiagnosticReports"))
    try:
        files = sorted((p for p in d.glob("Thozha-*.ips")), key=lambda p: p.stat().st_mtime,
                       reverse=True)
    except OSError:
        return []
    return [p.name for p in files[:limit]]


def export_report(dest: Path | None = None) -> Path:
    dest = dest or (LOG_DIR / f"thozha-diagnostics-{time.strftime('%Y%m%d-%H%M%S')}.json")
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    doc = {"generated": time.strftime("%Y-%m-%d %H:%M:%S"), "crashes": recent_crashes(),
           "events": list(reversed(recent(800)))}
    dest.write_text(json.dumps(doc, indent=1, ensure_ascii=False), encoding="utf-8")
    return dest
