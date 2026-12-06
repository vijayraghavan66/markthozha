"""Narrow adapter from a paired companion identity to Mark's task engine.

This module opens no network listener and performs no pairing. The future
gateway must authenticate a device before it calls this adapter; the adapter
then enforces per-device task ownership and durable idempotency. Companion
requests are limited to the shipped general/researcher agents, whose tools do
not include native desktop control.
"""
from __future__ import annotations

import hashlib
import hmac
import os
import re
import sqlite3
import threading
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path


_DEVICE_ID = re.compile(r"^[0-9a-f]{32}$")
_IDEMPOTENCY_KEY = re.compile(r"^[A-Za-z0-9._~-]{16,128}$")
_ALLOWED_AGENTS = frozenset(("general", "researcher"))
_MAX_OBJECTIVE_BYTES = 4096
_PENDING_RECOVERY_SECONDS = 120.0


class CompanionTaskError(ValueError):
    """A request rejected by the companion task boundary."""


class CompanionTaskPending(CompanionTaskError):
    """An identical request is still being committed by another worker."""


class CompanionTaskExpired(CompanionTaskError):
    """The task was pruned, but its idempotency tombstone is retained."""


class CompanionTaskAdapter:
    """Maps companion submissions onto a supplied durable ``TaskEngine``.

    ``database`` is private app data, not a caller-controlled path. SQLite
    stores only an idempotency key, device ID, request hash, task ID, and
    timestamps; task contents remain in the existing TaskStore.
    """

    def __init__(self, engine, database: str | Path):
        self.engine = engine
        self.database = Path(database).expanduser()
        if self.database.is_symlink():
            raise ValueError("companion request database must not be a symlink")
        self.database.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        try:
            os.chmod(self.database.parent, 0o700)
        except OSError:
            pass
        self._lock = threading.RLock()
        with self._connection() as db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS companion_requests (
                    device_id TEXT NOT NULL,
                    idempotency_key TEXT NOT NULL,
                    request_sha256 TEXT NOT NULL,
                    task_id TEXT NOT NULL DEFAULT '',
                    state TEXT NOT NULL DEFAULT 'pending',
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (device_id, idempotency_key)
                )
            """)

    def _connect(self):
        self.database.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        db = sqlite3.connect(self.database, timeout=5.0, isolation_level=None)
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA synchronous=FULL")
        try:
            os.chmod(self.database, 0o600)
        except OSError:
            pass
        return db

    @contextmanager
    def _connection(self):
        db = self._connect()
        try:
            yield db
        finally:
            db.close()

    @staticmethod
    def _validate(device_id: str, idempotency_key: str, objective: str,
                  agent: str) -> tuple[str, str, str, str]:
        device = str(device_id or "").strip().lower()
        key = str(idempotency_key or "").strip()
        text = str(objective or "").strip()
        profile = str(agent or "general").strip().lower()
        if not _DEVICE_ID.fullmatch(device):
            raise CompanionTaskError("the paired device identity is invalid")
        if not _IDEMPOTENCY_KEY.fullmatch(key):
            raise CompanionTaskError("the request idempotency key is invalid")
        try:
            objective_size = len(text.encode("utf-8"))
        except UnicodeEncodeError:
            raise CompanionTaskError("the request contains invalid Unicode") from None
        if not text or objective_size > _MAX_OBJECTIVE_BYTES:
            raise CompanionTaskError("the request must contain 1 to 4096 UTF-8 bytes")
        if profile not in _ALLOWED_AGENTS:
            raise CompanionTaskError("that task profile is not available to a companion")
        return device, key, text, profile

    def _find_task(self, device: str, key: str, request_hash: str = "") -> dict | None:
        for task in self.engine.store.all():
            metadata = task.get("companion_request")
            if not isinstance(metadata, dict):
                continue
            if metadata.get("device_id") != device or metadata.get("idempotency_key") != key:
                continue
            if request_hash and metadata.get("request_sha256") != request_hash:
                raise CompanionTaskError("that idempotency key was already used for another request")
            return task
        return None

    @staticmethod
    def _external_task_id(task: dict) -> str:
        metadata = task.get("companion_request")
        if not isinstance(metadata, dict):
            return ""
        device = str(metadata.get("device_id") or "")
        key = str(metadata.get("idempotency_key") or "")
        material = f"companion-task-v1\n{device}\n{key}".encode("utf-8")
        return hashlib.sha256(material).hexdigest()[:32]

    @staticmethod
    def _public_task(task: dict | None, *, idempotent_replay: bool | None = None) -> dict | None:
        """Project only companion-safe fields; never return storage paths/metadata."""
        if not task:
            return None
        events = []
        for seq, event in enumerate(task.get("events") or [], 1):
            if not isinstance(event, dict) or event.get("kind") != "progress":
                continue
            try:
                timestamp = datetime.fromtimestamp(float(event.get("t") or 0), timezone.utc).isoformat()
            except (TypeError, ValueError, OSError, OverflowError):
                timestamp = ""
            text = str(event.get("text") or "")[:500]
            events.append({"seq": seq, "event_type": "progress", "created_at": timestamp,
                           "message": text, "payload": {"step": text}})
        events = events[-50:]
        try:
            created = datetime.fromtimestamp(float(task.get("created") or 0), timezone.utc).isoformat()
        except (TypeError, ValueError, OSError, OverflowError):
            created = ""
        current = events[-1]["message"] if events else ""
        projected = {
            "id": CompanionTaskAdapter._external_task_id(task),
            "state": str(task.get("status") or "unknown"),
            "title": str(task.get("title") or "")[:70],
            "current_step": current,
            "created_at": created,
            "result": str(task.get("result") or "")[:8000],
            "report_available": bool(task.get("report")),
            "events": events,
        }
        if idempotent_replay is not None:
            projected["idempotent_replay"] = bool(idempotent_replay)
        return projected

    def submit(self, device_id: str, idempotency_key: str, objective: str,
               agent: str = "general") -> dict:
        # Keep one-process retries serialized through both reservation and task
        # creation. The SQLite reservation also protects against another app
        # process starting the same key while this process is working.
        with self._lock:
            return self._submit_locked(device_id, idempotency_key, objective, agent)

    def _submit_locked(self, device_id: str, idempotency_key: str, objective: str,
                       agent: str = "general") -> dict:
        device, key, text, profile = self._validate(
            device_id, idempotency_key, objective, agent)
        canonical_request = f"{profile}\n{text}".encode("utf-8")
        request_hash = hashlib.sha256(canonical_request).hexdigest()
        now = time.time()

        with self._lock, self._connection() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute(
                "SELECT request_sha256, task_id, state, created_at FROM companion_requests "
                "WHERE device_id=? AND idempotency_key=?", (device, key),
            ).fetchone()
            if row:
                saved_hash, task_id, state, created_at = row
                if saved_hash != request_hash:
                    db.execute("ROLLBACK")
                    raise CompanionTaskError("that idempotency key was already used for another request")
                if task_id:
                    task = self.engine.get(task_id)
                    if task is None:
                        db.execute("COMMIT")
                        raise CompanionTaskExpired("the original task has expired from local history")
                    db.execute("COMMIT")
                    return self._public_task(task, idempotent_replay=True)
                recovered = self._find_task(device, key, request_hash)
                if recovered:
                    db.execute(
                        "UPDATE companion_requests SET task_id=?, state=?, updated_at=? "
                        "WHERE device_id=? AND idempotency_key=?",
                        (recovered["id"], recovered.get("status", "queued"), now, device, key),
                    )
                    db.execute("COMMIT")
                    return self._public_task(recovered, idempotent_replay=True)
                if state == "pending" and now - float(created_at) < _PENDING_RECOVERY_SECONDS:
                    db.execute("COMMIT")
                    raise CompanionTaskPending("the identical task submission is still being committed")
                db.execute(
                    "UPDATE companion_requests SET state='pending', updated_at=? "
                    "WHERE device_id=? AND idempotency_key=?", (now, device, key),
                )
                db.execute(
                    "UPDATE companion_requests SET created_at=? "
                    "WHERE device_id=? AND idempotency_key=?", (now, device, key),
                )
            else:
                db.execute(
                    "INSERT INTO companion_requests "
                    "(device_id, idempotency_key, request_sha256, task_id, state, created_at, updated_at) "
                    "VALUES (?, ?, ?, '', 'pending', ?, ?)",
                    (device, key, request_hash, now, now),
                )
            db.execute("COMMIT")

        metadata = {
            "device_id": device,
            "idempotency_key": key,
            "request_sha256": request_hash,
        }
        try:
            task = self.engine.start(
                text,
                agent=profile,
                deliver="panel",
                origin="companion",
                title=text,
                extra={"companion_request": metadata},
            )
        except Exception:
            with self._connection() as db:
                db.execute(
                    "DELETE FROM companion_requests WHERE device_id=? AND idempotency_key=? "
                    "AND task_id='' AND state='pending'", (device, key),
                )
            raise

        with self._connection() as db:
            db.execute(
                "UPDATE companion_requests SET task_id=?, state=?, updated_at=? "
                "WHERE device_id=? AND idempotency_key=? AND request_sha256=?",
                (task["id"], task.get("status", "queued"), time.time(), device, key, request_hash),
            )
        return self._public_task(task, idempotent_replay=False)

    def get(self, device_id: str, idempotency_key: str) -> dict | None:
        device = str(device_id or "").strip().lower()
        key = str(idempotency_key or "").strip()
        if not _DEVICE_ID.fullmatch(device) or not _IDEMPOTENCY_KEY.fullmatch(key):
            raise CompanionTaskError("the paired device identity or request key is invalid")
        with self._lock, self._connection() as db:
            row = db.execute(
                "SELECT task_id FROM companion_requests WHERE device_id=? AND idempotency_key=?",
                (device, key),
            ).fetchone()
        if not row:
            return None
        if row[0]:
            return self._public_task(self.engine.get(row[0]))
        task = self._find_task(device, key)
        if task:
            with self._connection() as db:
                db.execute(
                    "UPDATE companion_requests SET task_id=?, state=?, updated_at=? "
                    "WHERE device_id=? AND idempotency_key=? AND task_id=''",
                    (task["id"], task.get("status", "queued"), time.time(), device, key),
                )
            return self._public_task(task)
        return None

    def cancel(self, device_id: str, idempotency_key: str) -> dict | None:
        public = self.get(device_id, idempotency_key)
        if public is None:
            return None
        device = str(device_id or "").strip().lower()
        key = str(idempotency_key or "").strip()
        with self._connection() as db:
            row = db.execute(
                "SELECT task_id FROM companion_requests WHERE device_id=? AND idempotency_key=?",
                (device, key),
            ).fetchone()
        internal_id = row[0] if row else ""
        if not internal_id:
            internal = self._find_task(device, key)
            internal_id = str(internal.get("id") or "") if internal else ""
        if not internal_id:
            return public
        self.engine.cancel(internal_id, finish=False)
        return self._public_task(self.engine.get(internal_id))

    def get_task(self, device_id: str, task_id: str) -> dict | None:
        device = str(device_id or "").strip().lower()
        tid = str(task_id or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device) or not re.fullmatch(r"[0-9a-f]{32}", tid):
            raise CompanionTaskError("the paired device or task identity is invalid")
        for task in self.engine.store.all():
            metadata = task.get("companion_request")
            if not isinstance(metadata, dict) or metadata.get("device_id") != device:
                continue
            if hmac.compare_digest(self._external_task_id(task), tid):
                return self._public_task(task)
        return None

    def list(self, device_id: str, *, state: str = "active", limit: int = 100) -> list[dict]:
        device = str(device_id or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device):
            raise CompanionTaskError("the paired device identity is invalid")
        if state not in ("active", "completed", "all"):
            raise CompanionTaskError("task state must be active, completed, or all")
        try:
            limit = max(1, min(100, int(limit)))
        except (TypeError, ValueError):
            limit = 100
        rows = []
        for task in reversed(self.engine.store.all()):
            metadata = task.get("companion_request")
            if not isinstance(metadata, dict) or metadata.get("device_id") != device:
                continue
            finished = task.get("status") in ("done", "failed", "cancelled")
            if state == "active" and finished:
                continue
            if state == "completed" and not finished:
                continue
            rows.append(self._public_task(task))
            if len(rows) >= limit:
                break
        return rows
