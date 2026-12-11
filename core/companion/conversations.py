"""Companion conversation synchronization (Thozha 5.2, API v1).

The Mac stays the single authority: the phone reads the same conversation
registry (``memory.conversations``) and message archive the Mac uses, so there
is one assistant with one history, not a phone copy.

Contract (all routes require a paired device with the ``assistant`` scope):

* ``GET  /v1/jarvis/conversations``                      → metadata only
* ``POST /v1/jarvis/conversations``  {title?, idempotency_key}
* ``GET  /v1/jarvis/conversations/{id}/messages?after=<message id>&limit=n``
* ``POST /v1/jarvis/conversations/{id}/messages`` {text, idempotency_key}
* ``GET  /v1/jarvis/context/instructions``                → owner-reviewed
  instructions + revision (no personal memory values)

A phone message is appended to *that* conversation and submitted as a
background task owned by it (``conversation_id``), so the result is filed into
the same chat by the task engine. The response reports the real task state
(``queued``); nothing here claims a reply was produced. Message cursors are the
archive's stable message IDs, so reconnecting clients resume without gaps or
duplicates. Duplicate submissions are idempotent per device + key.
"""
from __future__ import annotations

import hashlib
import re
import threading
from typing import Any

API_VERSION = 1
_ID32 = re.compile(r"^[0-9a-f]{32}$")
_MAX_TEXT_BYTES = 4096
_MAX_PAGE = 100


class CompanionConversationError(ValueError):
    pass


class CompanionConversationNotFound(LookupError):
    pass


class CompanionConversationAdapter:
    def __init__(self, store=None, history=None, task_adapter=None, instructions=None):
        self._store = store
        self._history = history
        self._tasks = task_adapter
        self._instructions = instructions
        self._lock = threading.Lock()
        self._created: dict[tuple[str, str], str] = {}

    # ── dependencies (lazy so module import stays side-effect free) ─────────
    def _st(self):
        if self._store is None:
            from memory.conversations import store
            self._store = store()
        return self._store

    def _hist(self):
        if self._history is None:
            from memory import conversation_history
            self._history = conversation_history._default
        return self._history

    # ── projections ────────────────────────────────────────────────────────
    @staticmethod
    def _public_conversation(row: dict, active: str) -> dict:
        return {"id": row["id"], "title": str(row.get("title") or "")[:80],
                "updated_at": float(row.get("updated_ts") or 0),
                "archived": bool(row.get("archived")), "active_on_mac": row["id"] == active}

    @staticmethod
    def _public_message(row: dict) -> dict:
        return {"id": row["id"], "role": row["role"], "text": row["text"],
                "timestamp": row.get("timestamp", ""), "source": row.get("source", "")}

    def _require(self, cid: str) -> dict:
        if not isinstance(cid, str) or not _ID32.fullmatch(cid):
            raise CompanionConversationError("conversation identity is invalid")
        row = self._st().get(cid)
        if not row:
            raise CompanionConversationNotFound("conversation not found")
        return row

    # ── reads ──────────────────────────────────────────────────────────────
    def list(self, *, archived: bool = False) -> dict:
        st = self._st()
        active = st.active()
        rows = [self._public_conversation(r, active) for r in st.list(archived=archived)
                if _ID32.fullmatch(str(r.get("id") or ""))]
        return {"api_version": API_VERSION, "conversations": rows[:200]}

    def messages(self, cid: str, *, after: str = "", limit: int = 50) -> dict:
        self._require(cid)
        limit = max(1, min(_MAX_PAGE, int(limit)))
        rows = self._hist().list(conversation_id=cid, limit=1000)
        if after:
            idx = next((i for i, r in enumerate(rows) if r.get("id") == after), None)
            if idx is None:
                # Unknown cursor (deleted/compacted): tell the client to resync
                # rather than silently skipping or duplicating messages.
                return {"api_version": API_VERSION, "conversation_id": cid,
                        "resync": True, "messages": [self._public_message(r) for r in rows[-limit:]],
                        "has_more": len(rows) > limit}
            rows = rows[idx + 1:]
            page = rows[:limit]
            return {"api_version": API_VERSION, "conversation_id": cid, "resync": False,
                    "messages": [self._public_message(r) for r in page],
                    "has_more": len(rows) > limit}
        return {"api_version": API_VERSION, "conversation_id": cid, "resync": False,
                "messages": [self._public_message(r) for r in rows[-limit:]],
                "has_more": len(rows) > limit}

    def instructions(self) -> dict:
        try:
            from memory import global_context as gc
            rows = self._instructions() if callable(self._instructions) else gc.instructions()
            rev = gc.revision()
        except Exception:
            rows, rev = [], ""
        return {"api_version": API_VERSION, "revision": rev,
                "instructions": [{"name": r.get("name", ""), "kind": r.get("kind", ""),
                                  "instruction": r.get("instruction", "")} for r in rows]}

    # ── writes ─────────────────────────────────────────────────────────────
    def create(self, device_id: str, idempotency_key: str, title: str = "") -> dict:
        if not isinstance(title, str) or len(title.encode("utf-8")) > 240:
            raise CompanionConversationError("title must be text up to 240 bytes")
        with self._lock:
            key = (device_id, idempotency_key)
            cid = self._created.get(key)
            replay = cid is not None
            if cid is None:
                # Creating from the phone must not hijack the Mac's live chat.
                cid = self._st().create(title.strip(), activate=False)
                self._created[key] = cid
                if len(self._created) > 512:
                    self._created.pop(next(iter(self._created)))
        row = self._st().get(cid) or {"id": cid}
        return {"api_version": API_VERSION, "idempotent_replay": replay,
                "conversation": self._public_conversation(row, self._st().active())}

    def send(self, device_id: str, cid: str, idempotency_key: str, text: str) -> dict:
        self._require(cid)
        if not isinstance(text, str) or not text.strip():
            raise CompanionConversationError("message text is required")
        if len(text.encode("utf-8")) > _MAX_TEXT_BYTES:
            raise CompanionConversationError("message must be 1 to 4096 UTF-8 bytes")
        if self._tasks is None:
            raise CompanionConversationError("the task service is unavailable")
        # The conversation is part of the idempotent request identity: the same
        # key reused for another chat is rejected by the task adapter's hash.
        task = self._tasks.submit(device_id, idempotency_key, text.strip(), "general",
                                  conversation_id=cid)
        if not task.get("idempotent_replay"):
            try:
                self._hist().append(cid, "user", text.strip(), source="companion")
                self._st().touch(cid, "user", text.strip())
            except Exception:
                pass
        return {"api_version": API_VERSION, "conversation_id": cid,
                "accepted": True, "delivery": "queued_as_task",
                "idempotent_replay": bool(task.get("idempotent_replay")), "task": task}


def request_digest(*parts: str) -> str:
    return hashlib.sha256("\n".join(parts).encode("utf-8")).hexdigest()
