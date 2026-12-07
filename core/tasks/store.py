"""core/tasks/store.py — tasks on disk, one JSON file each, written atomically.

A task is a small `<id>.json` holding what the task is and where it has got to
(the part the interface reads every couple of seconds), and one or more
`<id>[.<key>].turns.json` files holding model conversations — its checkpoints,
read only by the worker. Keeping them apart means listing tasks never parses a
conversation full of web pages. A research task keeps one conversation per
sub-question, hence the key.

Written through a temporary file and a rename, so a crash or a power cut
mid-write leaves the previous version rather than half of a new one.
"""
from __future__ import annotations

import json
import os
import secrets
import shutil
import tempfile
import threading
import time
from pathlib import Path

_MAX_EVENTS = 200
_KEEP_FINISHED = 100


def _set_private_mode(path: Path, *, directory: bool) -> None:
    """Apply owner-only POSIX modes; Windows uses the owner's inherited ACL."""
    if os.name == "nt":
        return
    os.chmod(path, 0o700 if directory else 0o600)


def ensure_private_dir(path: Path | str) -> Path:
    """Create or repair a private task-data directory, regardless of umask."""
    path = Path(path)
    if path.is_symlink():
        raise OSError("private task directory must not be a symbolic link")
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    if path.is_symlink() or not path.is_dir():
        raise OSError("private task path is not an ordinary directory")
    _set_private_mode(path, directory=True)
    return path


def set_private_file(path: Path | str) -> Path:
    """Repair an existing ordinary file to owner-read/write mode."""
    path = Path(path)
    if path.is_symlink() or not path.is_file():
        raise OSError("private task path must be an ordinary file")
    _set_private_mode(path, directory=False)
    return path


def private_copy(source: Path | str, target: Path | str) -> Path:
    """Copy a task input/artifact into private storage without inheriting mode."""
    source, target = Path(source), Path(target)
    ensure_private_dir(target.parent)
    if source.is_symlink() or not source.is_file() or target.is_symlink():
        raise OSError("task copy source and destination must be regular files")
    # Exclusive staging avoids a readable destination window under umask 022.
    fd, name = tempfile.mkstemp(prefix=f".{target.name}.", suffix=".tmp",
                                dir=str(target.parent))
    temporary = Path(name)
    try:
        if os.name != "nt":
            os.fchmod(fd, 0o600)
        with source.open("rb") as src, os.fdopen(fd, "wb") as dst:
            while chunk := src.read(128 * 1024):
                dst.write(chunk)
            dst.flush()
            os.fsync(dst.fileno())
        os.replace(temporary, target)
        _set_private_mode(target, directory=False)
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            temporary.unlink()
        except OSError:
            pass
        raise
    return target


def secure_private_tree(root: Path | str, *, max_entries: int = 100_000) -> int:
    """Repair existing task data without following symlinks.

    Returns the number of entries visited. Capping the walk keeps startup work
    bounded; the owner-only root still protects any entries beyond the cap.
    """
    root = ensure_private_dir(root)
    if os.name == "nt":
        return 0  # Windows access is governed by the user's inherited ACL.
    visited = 0
    for current, directories, files in os.walk(root, topdown=True, followlinks=False):
        here = Path(current)
        kept = []
        for name in directories:
            child = here / name
            if child.is_symlink():
                continue
            _set_private_mode(child, directory=True)
            kept.append(name)
            visited += 1
            if visited >= max(1, int(max_entries)):
                directories[:] = []
                return visited
        directories[:] = kept
        for name in files:
            child = here / name
            if child.is_symlink() or not child.is_file():
                continue
            _set_private_mode(child, directory=False)
            visited += 1
            if visited >= max(1, int(max_entries)):
                return visited
    return visited


def write_private_text(path: Path | str, text: str, *, encoding: str = "utf-8") -> None:
    """Atomically write private task data with restrictive mode before bytes."""
    path = Path(path)
    parent = ensure_private_dir(path.parent)
    if path.is_symlink():
        raise OSError("private task file must not be a symbolic link")
    fd, name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(parent))
    tmp = Path(name)
    try:
        if os.name != "nt":
            os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding=encoding) as stream:
            stream.write(str(text))
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp, path)
        _set_private_mode(path, directory=False)
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            tmp.unlink()
        except OSError:
            pass
        raise


def append_private_text(path: Path | str, text: str, *, encoding: str = "utf-8") -> None:
    """Append private task data without a default-umask readable window."""
    path = Path(path)
    parent = ensure_private_dir(path.parent)
    if path.is_symlink():
        raise OSError("private task file must not be a symbolic link")
    fd = os.open(path, os.O_APPEND | os.O_CREAT | os.O_WRONLY, 0o600)
    try:
        if os.name != "nt":
            os.fchmod(fd, 0o600)
        with os.fdopen(fd, "a", encoding=encoding) as stream:
            stream.write(str(text))
            stream.flush()
            os.fsync(stream.fileno())
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        raise


def new_id() -> str:
    return f"t{time.strftime('%m%d')}{secrets.token_hex(3)}"


def write_json(path: Path, data) -> None:
    path = Path(path)
    payload = json.dumps(data, ensure_ascii=False, indent=1)
    # A virus scanner or an indexer can hold the target for a moment on Windows;
    # retry an atomic rename, but never create a predictable/default-mode temp.
    for attempt in range(5):
        try:
            write_private_text(path, payload)
            return
        except PermissionError:
            if attempt == 4:
                raise
            time.sleep(0.05 * (attempt + 1))


def read_json(path: Path, default):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return default


class TaskStore:
    def __init__(self, root: Path):
        self.root = ensure_private_dir(Path(root))
        secure_private_tree(self.root)
        self._lock = threading.RLock()
        self._tasks: dict[str, dict] = {}
        for path in self.root.glob("*.json"):
            if path.name.endswith(".turns.json"):
                continue
            data = read_json(path, None)
            if isinstance(data, dict) and data.get("id"):
                self._tasks[data["id"]] = data

    # ── tasks ────────────────────────────────────────────────────────────────
    def _path(self, tid: str) -> Path:
        return self.root / f"{tid}.json"

    def workdir(self, tid: str) -> Path:
        return self.root / tid

    def create(self, task: dict) -> dict:
        with self._lock:
            self._tasks[task["id"]] = task
            write_json(self._path(task["id"]), task)
            self._prune()
            return json.loads(json.dumps(task))

    def get(self, tid: str) -> dict | None:
        with self._lock:
            t = self._tasks.get(str(tid or ""))
            return json.loads(json.dumps(t)) if t else None

    def mutate(self, tid: str, fn) -> dict | None:
        """Change a task under the lock and write it. `fn(task)` edits in place."""
        with self._lock:
            t = self._tasks.get(tid)
            if t is None:
                return None
            fn(t)
            if len(t.get("events") or []) > _MAX_EVENTS:
                t["events"] = t["events"][-_MAX_EVENTS:]
            write_json(self._path(tid), t)
            return json.loads(json.dumps(t))

    def update(self, tid: str, **fields) -> dict | None:
        return self.mutate(tid, lambda t: t.update(fields))

    def take_notes(self, tid: str) -> list[str]:
        """Atomically drain user follow-ups so concurrent notes cannot be lost."""
        with self._lock:
            task = self._tasks.get(tid)
            if task is None:
                return []
            notes = [str(note) for note in (task.get("notes_in") or []) if str(note)]
            if notes:
                task["notes_in"] = []
                write_json(self._path(tid), task)
            return notes

    def all(self) -> list[dict]:
        with self._lock:
            return sorted((json.loads(json.dumps(t)) for t in self._tasks.values()),
                          key=lambda t: t.get("created", 0))

    # ── checkpoints ──────────────────────────────────────────────────────────
    def _turns_path(self, tid: str, key: str = "") -> Path:
        return self.root / (f"{tid}.{key}.turns.json" if key else f"{tid}.turns.json")

    def load_turns(self, tid: str, key: str = "") -> list:
        data = read_json(self._turns_path(tid, key), [])
        return data if isinstance(data, list) else []

    def save_turns(self, tid: str, turns: list, key: str = "") -> None:
        write_json(self._turns_path(tid, key), turns)

    # ── housekeeping ─────────────────────────────────────────────────────────
    def _prune(self) -> None:
        """Keep recent finished tasks and outcomes still needed by active work.

        A completed child can remain the only durable copy of a specialist's
        result and workspace artifacts until its parent synthesizes. Likewise,
        an active dependent needs its completed prerequisite. Retention must
        not delete either relationship just because many unrelated tasks
        finished in the meantime.
        """
        active = {"queued", "scheduled", "running", "waiting_quota",
                  "waiting_children", "waiting_dependency"}
        protected: set[str] = set()
        for task in self._tasks.values():
            if task.get("status") not in active:
                continue
            protected.update(str(tid) for tid in task.get("children") or [] if tid)
            protected.update(str(tid) for tid in task.get("depends_on") or [] if tid)
            parent_id = str(task.get("parent_task_id") or "")
            parent = self._tasks.get(parent_id) if parent_id else None
            if parent and parent.get("status") in active:
                protected.add(str(task.get("id") or ""))
        finished = sorted((t for t in self._tasks.values()
                           if t.get("status") in ("done", "failed", "cancelled")),
                          key=lambda t: t.get("created", 0))
        for t in finished[:-_KEEP_FINISHED]:
            if t["id"] in protected:
                continue
            tid = t["id"]
            self._tasks.pop(tid, None)
            for p in [self._path(tid)] + list(self.root.glob(f"{tid}.*turns.json")):
                try:
                    p.unlink()
                except OSError:
                    pass
            shutil.rmtree(self.workdir(tid), ignore_errors=True)
