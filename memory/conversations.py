"""Persistent conversation registry (Thozha 5.1).

Messages stay in ``conversation_history.jsonl`` (one archive, keyed by
``conversation_id``). This module owns the *metadata*: title, archived flag,
timestamps and which conversation is active. It is the single authority for
"which chat am I in", shared by the voice runtime, Mini Thozha, the workspace
and the task engine (tasks record the conversation that started them).

Migration: conversations that already exist in the history archive but have
no metadata entry are adopted on first load, titled from their first user
line, so no existing history is lost.
"""
from __future__ import annotations

import json
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Callable

from core.paths import memory_dir
from memory.private_io import ensure_private_dir, write_private_text

STORE_PATH = memory_dir() / "conversations.json"
MAX_TITLE = 80
_lock = threading.RLock()


def _now() -> float:
    return time.time()


def _title_from(text: str) -> str:
    words = " ".join(str(text or "").split())
    if not words:
        return "New conversation"
    return (words[:MAX_TITLE - 1] + "…") if len(words) > MAX_TITLE else words


def _title_worthy(text: str) -> bool:
    """A first user line good enough to title a chat: plausible script for the
    user's languages and at least two words (filters 'Leah', '응.', noise)."""
    t = " ".join(str(text or "").split())
    if len(t.split()) < 2:
        return False
    try:
        from core.speech_gate import transcript_plausible
        from memory.config_manager import get_language_pref
        return transcript_plausible(t, get_language_pref())
    except Exception:
        return True


class ConversationStore:
    def __init__(self, path: Path | str | None = None, history=None):
        self.path = Path(path) if path is not None else STORE_PATH
        self._history = history            # injectable for tests
        self._listeners: list[Callable[[str], None]] = []
        self._migrated = False

    # ── persistence ─────────────────────────────────────────────────────────
    def _hist(self):
        if self._history is None:
            from memory import conversation_history as ch
            return ch._default
        return self._history

    def _load(self) -> dict[str, Any]:
        ensure_private_dir(self.path.parent)
        data: dict[str, Any] = {"schema": 1, "active": "", "conversations": {}}
        if self.path.exists():
            try:
                raw = json.loads(self.path.read_text(encoding="utf-8"))
                if isinstance(raw, dict) and isinstance(raw.get("conversations"), dict):
                    data.update(raw)
            except (OSError, json.JSONDecodeError):
                pass
        if not self._migrated:
            self._migrated = True
            if self._adopt_existing(data):
                self._save(data)
        return data

    def _save(self, data: dict[str, Any]) -> None:
        write_private_text(self.path, json.dumps(data, ensure_ascii=False, indent=1))

    def _adopt_existing(self, data: dict[str, Any]) -> bool:
        changed = False
        try:
            groups = self._hist().conversations()
        except Exception:
            return False
        for g in groups:
            cid = g["conversation_id"]
            if cid in data["conversations"]:
                continue
            data["conversations"][cid] = {
                "id": cid, "title": _title_from(g.get("preview") or "Earlier conversation"),
                "created": g.get("started", ""), "updated_ts": 0.0,
                "updated": g.get("updated", ""), "archived": False, "migrated": True,
            }
            changed = True
        return changed

    def on_change(self, fn: Callable[[str], None]) -> None:
        self._listeners.append(fn)

    def _emit(self, cid: str) -> None:
        for fn in list(self._listeners):
            try:
                fn(cid)
            except Exception:
                pass

    # ── queries ─────────────────────────────────────────────────────────────
    def get(self, cid: str) -> dict[str, Any] | None:
        with _lock:
            row = self._load()["conversations"].get(str(cid or ""))
            return dict(row) if row else None

    def list(self, *, archived: bool = False, query: str = "") -> list[dict[str, Any]]:
        q = " ".join(str(query or "").casefold().split())
        with _lock:
            data = self._load()
        rows = [dict(r) for r in data["conversations"].values()
                if bool(r.get("archived")) == archived]
        if q:
            hits = set()
            try:
                hits = {r["conversation_id"] for r in self._hist().search(q, limit=500)}
            except Exception:
                pass
            rows = [r for r in rows if q in r.get("title", "").casefold() or r["id"] in hits]
        rows.sort(key=lambda r: (float(r.get("updated_ts") or 0), r.get("updated", "")),
                  reverse=True)
        return rows

    def active(self) -> str:
        """The active conversation id; creates one if none exists."""
        with _lock:
            data = self._load()
            cid = data.get("active") or ""
            row = data["conversations"].get(cid)
            if row and not row.get("archived"):
                return cid
            live = [r for r in data["conversations"].values() if not r.get("archived")]
            if live:
                live.sort(key=lambda r: float(r.get("updated_ts") or 0), reverse=True)
                data["active"] = live[0]["id"]
                self._save(data)
                return data["active"]
        return self.create()

    def turns(self, cid: str, limit: int = 40) -> list[dict[str, Any]]:
        try:
            return self._hist().list(conversation_id=cid, limit=limit)
        except Exception:
            return []

    # ── mutations ───────────────────────────────────────────────────────────
    def create(self, title: str = "", *, activate: bool = True) -> str:
        cid = uuid.uuid4().hex
        with _lock:
            data = self._load()
            data["conversations"][cid] = {
                "id": cid, "title": _title_from(title) if title else "New conversation",
                "auto_title": not title, "created": time.strftime("%Y-%m-%dT%H:%M:%S"),
                "updated_ts": _now(), "updated": "", "archived": False,
            }
            if activate:
                data["active"] = cid
            self._save(data)
        if activate:
            self._emit(cid)
        return cid

    def switch(self, cid: str) -> bool:
        with _lock:
            data = self._load()
            row = data["conversations"].get(str(cid or ""))
            if not row:
                return False
            if data.get("active") == cid:
                return True
            row["archived"] = False
            data["active"] = cid
            self._save(data)
        self._emit(cid)
        return True

    def rename(self, cid: str, title: str) -> bool:
        title = _title_from(title)
        with _lock:
            data = self._load()
            row = data["conversations"].get(str(cid or ""))
            if not row or not title.strip():
                return False
            row["title"], row["auto_title"] = title, False
            self._save(data)
        return True

    def touch(self, cid: str, role: str = "", text: str = "") -> None:
        """Record activity; auto-title a fresh chat from its first user line."""
        with _lock:
            data = self._load()
            row = data["conversations"].get(str(cid or ""))
            if not row:
                row = data["conversations"][cid] = {
                    "id": cid, "title": "New conversation", "auto_title": True,
                    "created": time.strftime("%Y-%m-%dT%H:%M:%S"), "archived": False}
            row["updated_ts"] = _now()
            row["updated"] = time.strftime("%Y-%m-%dT%H:%M:%S")
            if role == "user" and row.get("auto_title") and _title_worthy(text):
                row["title"], row["auto_title"] = _title_from(text), False
            row["turns"] = int(row.get("turns") or 0) + 1
            self._save(data)

    # ── cleanup (never deletes; archives only) ──────────────────────────────
    def cleanup_candidates(self) -> list[dict[str, Any]]:
        """Active conversations that look like noise: implausible-script title
        (Hangul/Devanagari/Spanish for a Tamil/English speaker), or very short
        with few user turns. Returned for review; nothing is changed."""
        from core.speech_gate import transcript_plausible
        try:
            from memory.config_manager import get_language_pref
            pref = get_language_pref()
        except Exception:
            pref = "auto"
        try:
            counts: dict[str, int] = {}
            for g in self._hist().conversations():
                counts[g["conversation_id"]] = int(g.get("message_count") or 0)
        except Exception:
            counts = {}
        out = []
        with _lock:
            data = self._load()
            active = data.get("active")
        for r in data["conversations"].values():
            if r.get("archived") or r["id"] == active:
                continue
            title = r.get("title") or ""
            reason = ""
            if not transcript_plausible(title, pref):
                reason = "unrecognised language"
            elif len(title.split()) <= 1 and counts.get(r["id"], 0) <= 2:
                reason = "very short"
            if reason:
                out.append({"id": r["id"], "title": title, "reason": reason})
        return out

    def archive_many(self, ids) -> int:
        """Bulk archive (reversible via restore). Never archives the active chat."""
        n = 0
        with _lock:
            data = self._load()
            active = data.get("active")
            for cid in ids:
                row = data["conversations"].get(str(cid))
                if row and not row.get("archived") and cid != active:
                    row["archived"] = True
                    n += 1
            if n:
                self._save(data)
        return n

    def archive(self, cid: str, archived: bool = True) -> bool:
        switched_to = ""
        with _lock:
            data = self._load()
            row = data["conversations"].get(str(cid or ""))
            if not row:
                return False
            row["archived"] = bool(archived)
            if archived and data.get("active") == cid:
                data["active"] = ""
            self._save(data)
            if archived and not data["active"]:
                switched_to = "pending"
        if switched_to:
            self._emit(self.active())
        return True

    def delete(self, cid: str) -> int:
        """Remove metadata and every stored message of that conversation."""
        was_active = False
        with _lock:
            data = self._load()
            if cid not in data["conversations"]:
                return 0
            data["conversations"].pop(cid)
            was_active = data.get("active") == cid
            if was_active:
                data["active"] = ""
            self._save(data)
        try:
            removed = self._hist().delete_conversation(cid)
        except Exception:
            removed = 0
        if was_active:
            self._emit(self.active())
        return removed


_default: ConversationStore | None = None


def store() -> ConversationStore:
    global _default
    if _default is None:
        _default = ConversationStore()
    return _default
