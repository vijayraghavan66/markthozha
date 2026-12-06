"""Durable companion development jobs backed by the restricted Codex runner.

Jobs require a paired identity with an explicitly granted ``development``
scope. Each job reserves one new project folder; it never edits an existing
project. Codex writes only inside that empty folder, and generated files are
not executed and dependencies are not installed.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
import threading
import time
from contextlib import contextmanager
from pathlib import Path

from core.codex_workspace import (
    MAX_ARTIFACTS,
    CodexWorkspaceCancelled,
    CodexWorkspaceError,
    CodexWorkspaceTimeout,
    build_project,
)


_DEVICE_ID = re.compile(r"^[0-9a-f]{32}$")
_IDEMPOTENCY_KEY = re.compile(r"^[A-Za-z0-9._~-]{16,128}$")
_PROJECT_NAME = re.compile(r"^[a-z0-9][a-z0-9_-]{0,47}$")
_MAX_OBJECTIVE_BYTES = 4096
_MAX_QUEUE = 8
_MAX_TIMEOUT_SECONDS = 900
_MAX_EVENTS = 100


class CompanionDevelopmentError(ValueError):
    """A companion coding request rejected by the bounded development path."""


def _public_id(device_id: str, idempotency_key: str) -> str:
    digest = hashlib.sha256(f"companion-dev-v1\n{device_id}\n{idempotency_key}".encode()).hexdigest()
    return digest[:32]


def _default_codex_model() -> str:
    """Require the user's chosen coding provider to be Codex CLI and signed in."""
    try:
        from memory.config_manager import get_coding_provider, get_provider_config
        from providers.llm_codex_cli import CodexCLI
        selected = str(get_coding_provider() or "").split("@", 1)[0]
        if selected != "codex_cli":
            raise CompanionDevelopmentError("select Codex CLI as the coding provider before remote development")
        cfg = get_provider_config("codex_cli")
        provider = CodexCLI(cfg)
        ok, _message = provider.probe()
        if not ok:
            raise CompanionDevelopmentError("Codex CLI must be installed and signed in before remote development")
        return provider.model
    except CompanionDevelopmentError:
        raise
    except Exception:
        raise CompanionDevelopmentError("Codex CLI is unavailable for remote development") from None


def _name_from_request(objective: str, device_id: str, key: str) -> str:
    seed = re.sub(r"[^a-zA-Z0-9]+", "_", objective.lower()).strip("_")[:24].strip("_")
    suffix = hashlib.sha256(f"{device_id}\n{key}".encode()).hexdigest()[:10]
    return f"mobile_{suffix}_{seed or 'project'}"[:48].rstrip("_")


class CompanionDevelopmentAdapter:
    """A small persistent queue for scoped companion code-generation requests.

    ``authorized_scopes`` must come from the authenticated paired-device
    record, never from the request body. ``is_still_authorized`` is checked
    again immediately before the Codex process starts, so queued work from a
    revoked or downgraded device does not begin after a restart.
    """

    def __init__(self, database: str | Path, projects_root: str | Path, *,
                 builder=None, model_selector=None, is_still_authorized=None,
                 timeout_seconds: int = 600, max_queue: int = _MAX_QUEUE,
                 clock=time.time):
        self.database = Path(database).expanduser()
        self.projects_root = Path(projects_root).expanduser()
        if self.database.is_symlink() or self.projects_root.is_symlink():
            raise CompanionDevelopmentError("development storage roots must not be symlinks")
        self.database.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        try:
            os.chmod(self.database.parent, 0o700)
        except OSError:
            pass
        self._builder = builder or build_project
        self._model_selector = model_selector or _default_codex_model
        self._is_still_authorized = is_still_authorized or (lambda _device: False)
        self.timeout_seconds = max(10, min(_MAX_TIMEOUT_SECONDS, int(timeout_seconds)))
        self.max_queue = max(1, min(32, int(max_queue)))
        self._clock = clock
        self._condition = threading.Condition(threading.RLock())
        self._worker: threading.Thread | None = None
        self._stopping = False
        self._cancel_events: dict[str, threading.Event] = {}
        self._create_schema_and_recover()

    def _authorized(self, device_id: str) -> bool:
        try:
            return bool(self._is_still_authorized(device_id))
        except Exception:
            return False

    def _connect(self):
        db = sqlite3.connect(self.database, timeout=5.0, isolation_level=None)
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA synchronous=FULL")
        try:
            os.chmod(self.database, 0o600)
        except OSError:
            pass
        return db

    @contextmanager
    def _db(self):
        db = self._connect()
        try:
            yield db
        finally:
            db.close()

    def _create_schema_and_recover(self):
        now = float(self._clock())
        with self._db() as db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS development_jobs (
                    task_id TEXT PRIMARY KEY,
                    device_id TEXT NOT NULL,
                    idempotency_key TEXT NOT NULL,
                    request_sha256 TEXT NOT NULL,
                    objective TEXT NOT NULL,
                    project_name TEXT NOT NULL UNIQUE,
                    state TEXT NOT NULL,
                    codex_model TEXT NOT NULL DEFAULT '',
                    created_at REAL NOT NULL,
                    started_at REAL NOT NULL DEFAULT 0,
                    updated_at REAL NOT NULL,
                    finished_at REAL NOT NULL DEFAULT 0,
                    files_json TEXT NOT NULL DEFAULT '[]',
                    events_json TEXT NOT NULL DEFAULT '[]',
                    result_text TEXT NOT NULL DEFAULT '',
                    error TEXT NOT NULL DEFAULT '',
                    cancel_requested INTEGER NOT NULL DEFAULT 0,
                    UNIQUE(device_id, idempotency_key)
                )
            """)
            # A partially written workspace is never automatically resumed or
            # overwritten. Queued jobs are safe to restart because their folder
            # is still empty; in-flight work is marked interrupted for review.
            db.execute(
                "UPDATE development_jobs SET state='interrupted', updated_at=?, finished_at=?, "
                "error='The desktop restarted during this build; existing files were left unchanged.' "
                "WHERE state='running'", (now, now),
            )

    @staticmethod
    def _validate_request(device_id: str, idempotency_key: str, objective: str,
                          project_name: str, authorized_scopes) -> tuple[str, str, str, str]:
        device = str(device_id or "").strip().lower()
        key = str(idempotency_key or "").strip()
        if not _DEVICE_ID.fullmatch(device):
            raise CompanionDevelopmentError("paired device identity is invalid")
        if not _IDEMPOTENCY_KEY.fullmatch(key):
            raise CompanionDevelopmentError("request idempotency key is invalid")
        if "development" not in set(authorized_scopes or ()):
            raise CompanionDevelopmentError("this paired device has no development capability")
        if not isinstance(objective, str):
            raise CompanionDevelopmentError("development request must be text")
        text = objective.strip()
        try:
            size = len(text.encode("utf-8"))
        except UnicodeEncodeError:
            raise CompanionDevelopmentError("development request contains invalid Unicode") from None
        if not text or size > _MAX_OBJECTIVE_BYTES:
            raise CompanionDevelopmentError("development request must contain 1 to 4096 UTF-8 bytes")
        name = str(project_name or "").strip().lower()
        if name and not _PROJECT_NAME.fullmatch(name):
            raise CompanionDevelopmentError("project name must use lowercase letters, digits, _ or -")
        if not name:
            name = _name_from_request(text, device, key)
        return device, key, text, name

    def submit(self, device_id: str, idempotency_key: str, objective: str, *,
               authorized_scopes, project_name: str = "") -> dict:
        device, key, text, name = self._validate_request(
            device_id, idempotency_key, objective, project_name, authorized_scopes)
        if not self._authorized(device):
            raise CompanionDevelopmentError("development capability is not currently authorized")
        request_hash = hashlib.sha256(f"development\n{name}\n{text}".encode("utf-8")).hexdigest()
        public_id = _public_id(device, key)
        now = float(self._clock())

        with self._condition, self._db() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute(
                "SELECT request_sha256 FROM development_jobs WHERE device_id=? AND idempotency_key=?",
                (device, key),
            ).fetchone()
            if row:
                if row[0] != request_hash:
                    db.execute("ROLLBACK")
                    raise CompanionDevelopmentError("idempotency key was already used for a different build")
                db.execute("COMMIT")
                replay = self.get(device, public_id)
                if replay is not None:
                    replay["idempotent_replay"] = True
                return replay

            pending = db.execute(
                "SELECT COUNT(*) FROM development_jobs WHERE state IN ('queued','running')"
            ).fetchone()[0]
            if int(pending) >= self.max_queue:
                db.execute("ROLLBACK")
                raise CompanionDevelopmentError("the development queue is full")

            selected_model = self._model_selector()
            try:
                root = self.projects_root
                if root.exists() and root.is_symlink():
                    raise CompanionDevelopmentError("project root must not be a symlink")
                root.mkdir(parents=True, exist_ok=True)
                root = root.resolve()
                project_dir = root / name
                if project_dir.exists() or project_dir.is_symlink():
                    raise CompanionDevelopmentError("remote builds require a new project folder")
                # Reserve a new directory exclusively so two requests cannot
                # target the same workspace before the Codex worker starts.
                project_dir.mkdir()
            except Exception:
                db.execute("ROLLBACK")
                raise
            try:
                db.execute(
                    "INSERT INTO development_jobs(task_id, device_id, idempotency_key, request_sha256, "
                    "objective, project_name, state, codex_model, created_at, updated_at) "
                    "VALUES (?, ?, ?, ?, ?, ?, 'queued', ?, ?, ?)",
                    (public_id, device, key, request_hash, text, name, str(selected_model or ""), now, now),
                )
                db.execute("COMMIT")
            except Exception:
                db.execute("ROLLBACK")
                try:
                    project_dir.rmdir()
                except OSError:
                    pass
                raise
            self._condition.notify_all()
        self.start_scheduler()
        created = self.get(device, public_id)
        if created is not None:
            created["idempotent_replay"] = False
        return created

    def start_scheduler(self):
        with self._condition:
            if self._worker and self._worker.is_alive():
                self._condition.notify_all()
                return
            self._stopping = False
            self._worker = threading.Thread(target=self._worker_loop,
                                            name="companion-codex-builder", daemon=True)
            self._worker.start()

    def _next_job(self):
        with self._db() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute(
                "SELECT task_id, device_id, objective, project_name, codex_model "
                "FROM development_jobs WHERE state='queued' ORDER BY created_at LIMIT 1"
            ).fetchone()
            if not row:
                db.execute("COMMIT")
                return None
            task_id, device, objective, name, model = row
            changed = db.execute(
                "UPDATE development_jobs SET state='running', started_at=?, updated_at=? "
                "WHERE task_id=? AND state='queued'", (self._clock(), self._clock(), task_id),
            ).rowcount
            if changed != 1:
                db.execute("ROLLBACK")
                return None
            db.execute("COMMIT")
        return {"task_id": task_id, "device_id": device, "objective": objective,
                "project_name": name, "model": model}

    def _append_event(self, task_id: str, message: str):
        safe = str(message or "")[:240]
        now = float(self._clock())
        with self._db() as db:
            row = db.execute("SELECT events_json FROM development_jobs WHERE task_id=?",
                             (task_id,)).fetchone()
            if not row:
                return
            try:
                events = json.loads(row[0])
                if not isinstance(events, list):
                    events = []
            except Exception:
                events = []
            events.append({"at": now, "message": safe})
            events = events[-100:]
            db.execute("UPDATE development_jobs SET events_json=?, updated_at=? WHERE task_id=?",
                       (json.dumps(events, separators=(",", ":")), now, task_id))

    def _set_terminal(self, task_id: str, state: str, *, files=(), result="", error=""):
        now = float(self._clock())
        with self._db() as db:
            db.execute(
                "UPDATE development_jobs SET state=?, files_json=?, result_text=?, error=?, "
                "updated_at=?, finished_at=? WHERE task_id=?",
                (state, json.dumps(list(files), ensure_ascii=False), str(result)[:8000],
                 str(error)[:400], now, now, task_id),
            )

    def _cancel_requested(self, task_id: str) -> bool:
        with self._db() as db:
            row = db.execute(
                "SELECT cancel_requested FROM development_jobs WHERE task_id=?", (task_id,)
            ).fetchone()
        return bool(row and row[0])

    def _run_job(self, job: dict):
        task_id = job["task_id"]
        device_id = job["device_id"]
        cancel_event = threading.Event()
        with self._condition:
            self._cancel_events[task_id] = cancel_event
        try:
            if self._cancel_requested(task_id):
                self._set_terminal(task_id, "cancelled", error="paired device was revoked before build start")
                return
            # Recheck the pairing's capability before executing after a queue
            # delay or restart. The transport must inject an owner-backed check.
            if not self._authorized(device_id):
                self._set_terminal(task_id, "revoked", error="development capability is no longer active")
                return
            root = self.projects_root.resolve()
            project_dir = root / job["project_name"]
            if (project_dir.parent != root or project_dir.is_symlink()
                    or not project_dir.is_dir() or next(project_dir.iterdir(), None) is not None):
                self._set_terminal(task_id, "failed", error="reserved project folder is no longer empty")
                return
            self._append_event(task_id, "Codex is preparing a restricted new-project workspace.")
            result = self._builder(
                project_dir,
                job["objective"],
                approved=True,
                approved_root=root,
                model=job["model"],
                timeout_seconds=self.timeout_seconds,
                cancel_event=cancel_event,
                progress=lambda line: self._append_event(task_id, line),
            )
            self._set_terminal(task_id, "completed", files=result.files,
                               result=f"Created {len(result.files)} files in {job['project_name']}.")
        except CodexWorkspaceCancelled:
            self._set_terminal(task_id, "cancelled", error="build cancelled")
        except CodexWorkspaceTimeout:
            self._set_terminal(task_id, "failed", error="Codex build exceeded its time limit")
        except CodexWorkspaceError as exc:
            self._set_terminal(task_id, "failed", error=str(exc))
        except Exception as exc:
            self._set_terminal(task_id, "failed", error=type(exc).__name__)
        finally:
            with self._condition:
                self._cancel_events.pop(task_id, None)
                self._condition.notify_all()

    def _worker_loop(self):
        while True:
            with self._condition:
                if self._stopping:
                    return
            job = self._next_job()
            if job is None:
                with self._condition:
                    if self._stopping:
                        return
                    self._condition.wait(timeout=0.5)
                continue
            self._run_job(job)

    def get(self, device_id: str, task_id: str) -> dict | None:
        device = str(device_id or "").strip().lower()
        tid = str(task_id or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device) or not re.fullmatch(r"[0-9a-f]{32}", tid):
            raise CompanionDevelopmentError("the paired device or development task identity is invalid")
        with self._db() as db:
            row = db.execute(
                "SELECT task_id, project_name, state, created_at, started_at, updated_at, finished_at, "
                "files_json, events_json, result_text, error, cancel_requested "
                "FROM development_jobs WHERE device_id=? AND task_id=?", (device, tid),
            ).fetchone()
        if not row:
            return None
        (task_id, project_name, state, created, started, updated, finished,
         files_raw, events_raw, result, error, cancel_requested) = row
        try:
            files = json.loads(files_raw)
        except Exception:
            files = []
        try:
            events = json.loads(events_raw)
        except Exception:
            events = []
        display_state = "cancelling" if state == "running" and cancel_requested else state
        return {
            "task_id": task_id,
            "state": display_state,
            "project_name": project_name,
            "created_at": self._iso(created),
            "started_at": self._iso(started) if started else "",
            "updated_at": self._iso(updated),
            "finished_at": self._iso(finished) if finished else "",
            "files": files[:MAX_ARTIFACTS],
            "events": events[-50:] if isinstance(events, list) else [],
            "summary": str(result or error or state)[:500],
            "result_text": str(result or "")[:8000] or None,
        }

    def _require_development_authorization(self, device_id: str, authorized_scopes):
        device = str(device_id or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device):
            raise CompanionDevelopmentError("paired device identity is invalid")
        if "development" not in set(authorized_scopes or ()):
            raise CompanionDevelopmentError("this paired device has no development capability")
        if not self._authorized(device):
            raise CompanionDevelopmentError("development capability is not currently authorized")
        return device

    @staticmethod
    def _require_assistant_scope(device_id: str, authorized_scopes) -> str:
        """Read/cancel a prior job with the paired assistant scope after dev is revoked."""
        device = str(device_id or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device):
            raise CompanionDevelopmentError("paired device identity is invalid")
        if "assistant" not in set(authorized_scopes or ()):
            raise CompanionDevelopmentError("the paired assistant capability is required")
        return device

    def get_by_idempotency(self, device_id: str, idempotency_key: str, *,
                           authorized_scopes) -> dict | None:
        """Owner-scoped status lookup matching the Android link-task routes."""
        device = self._require_assistant_scope(device_id, authorized_scopes)
        key = str(idempotency_key or "").strip()
        if not _IDEMPOTENCY_KEY.fullmatch(key):
            raise CompanionDevelopmentError("request idempotency key is invalid")
        with self._db() as db:
            row = db.execute(
                "SELECT task_id FROM development_jobs WHERE device_id=? AND idempotency_key=?",
                (device, key),
            ).fetchone()
        return self.get(device, row[0]) if row else None

    def list_for_device(self, device_id: str, *, authorized_scopes,
                        state: str = "active", limit: int = 20) -> list[dict]:
        """Bounded device-scoped status projection for companion task lists."""
        device = self._require_assistant_scope(device_id, authorized_scopes)
        if state not in ("active", "completed", "all"):
            raise CompanionDevelopmentError("state must be active, completed, or all")
        try:
            limit = max(1, min(100, int(limit)))
        except (TypeError, ValueError):
            limit = 20
        if state == "active":
            states = ("queued", "running")
        elif state == "completed":
            states = ("completed", "failed", "cancelled", "interrupted", "revoked")
        else:
            states = ()
        with self._db() as db:
            if states:
                placeholders = ",".join("?" for _ in states)
                rows = db.execute(
                    f"SELECT task_id FROM development_jobs WHERE device_id=? AND state IN ({placeholders}) "
                    "ORDER BY created_at DESC LIMIT ?",
                    (device, *states, limit),
                ).fetchall()
            else:
                rows = db.execute(
                    "SELECT task_id FROM development_jobs WHERE device_id=? "
                    "ORDER BY created_at DESC LIMIT ?", (device, limit),
                ).fetchall()
        return [task for row in rows if (task := self.get(device, row[0])) is not None]

    def _iso(self, value):
        try:
            from datetime import datetime, timezone
            return datetime.fromtimestamp(float(value), timezone.utc).isoformat().replace("+00:00", "Z")
        except Exception:
            return ""

    def cancel(self, device_id: str, task_id: str) -> dict | None:
        device = str(device_id or "").strip().lower()
        tid = str(task_id or "").strip().lower()
        current = self.get(device, tid)
        if current is None:
            return None
        with self._condition, self._db() as db:
            if current["state"] == "queued":
                now = float(self._clock())
                db.execute("UPDATE development_jobs SET state='cancelled', cancel_requested=1, "
                           "updated_at=?, finished_at=? WHERE device_id=? AND task_id=? AND state='queued'",
                           (now, now, device, tid))
            elif current["state"] == "running":
                db.execute("UPDATE development_jobs SET cancel_requested=1, updated_at=? "
                           "WHERE device_id=? AND task_id=? AND state='running'",
                           (float(self._clock()), device, tid))
                event = self._cancel_events.get(tid)
                if event:
                    event.set()
            self._condition.notify_all()
        return self.get(device, tid)

    def cancel_by_idempotency(self, device_id: str, idempotency_key: str, *,
                              authorized_scopes) -> dict | None:
        """Cancel a job using the stable request key used by Android clients."""
        device = self._require_assistant_scope(device_id, authorized_scopes)
        key = str(idempotency_key or "").strip()
        if not _IDEMPOTENCY_KEY.fullmatch(key):
            raise CompanionDevelopmentError("request idempotency key is invalid")
        with self._db() as db:
            row = db.execute(
                "SELECT task_id FROM development_jobs WHERE device_id=? AND idempotency_key=?",
                (device, key),
            ).fetchone()
        return self.cancel(device, row[0]) if row else None

    def revoke_device_jobs(self, device_id: str) -> dict[str, int]:
        """Cancel queued builds and signal in-flight Codex work for a revoked device.

        Completed, failed, interrupted, and already-cancelled records are left
        intact so local owner history remains available.
        """
        device = str(device_id or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device):
            raise CompanionDevelopmentError("paired device identity is invalid")
        now = float(self._clock())
        with self._condition, self._db() as db:
            db.execute("BEGIN IMMEDIATE")
            rows = db.execute(
                "SELECT task_id, state FROM development_jobs WHERE device_id=? "
                "AND state IN ('queued','running')", (device,),
            ).fetchall()
            queued_ids = [row[0] for row in rows if row[1] == "queued"]
            running_ids = [row[0] for row in rows if row[1] == "running"]
            if queued_ids:
                placeholders = ",".join("?" for _ in queued_ids)
                queued_count = db.execute(
                    "UPDATE development_jobs SET state='cancelled', cancel_requested=1, "
                    "error='paired device was revoked', updated_at=?, finished_at=? "
                    f"WHERE device_id=? AND state='queued' AND task_id IN ({placeholders})",
                    (now, now, device, *queued_ids),
                ).rowcount
            else:
                queued_count = 0
            if running_ids:
                placeholders = ",".join("?" for _ in running_ids)
                running_count = db.execute(
                    "UPDATE development_jobs SET cancel_requested=1, updated_at=? "
                    f"WHERE device_id=? AND state='running' AND task_id IN ({placeholders})",
                    (now, device, *running_ids),
                ).rowcount
            else:
                running_count = 0
            db.execute("COMMIT")
            for task_id in running_ids:
                event = self._cancel_events.get(task_id)
                if event:
                    event.set()
            self._condition.notify_all()
        return {"queued_cancelled": int(queued_count),
                "running_cancellation_requested": int(running_count)}

    def start_scheduler(self):
        """Resume safe queued jobs after restart; interrupted work stays terminal."""
        with self._condition:
            if self._worker and self._worker.is_alive():
                return
            self._stopping = False
            self._worker = threading.Thread(target=self._worker_loop,
                                            name="companion-development-jobs", daemon=True)
            self._worker.start()

    def shutdown(self, wait: float = 0.0):
        with self._condition:
            self._stopping = True
            for event in self._cancel_events.values():
                event.set()
            worker = self._worker
            self._condition.notify_all()
        if worker is not None:
            worker.join(max(0.0, float(wait)))
