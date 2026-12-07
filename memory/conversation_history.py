"""Local, text-only conversation history with explicit owner controls.

Only completed user/assistant transcript text is stored. Audio, screenshots,
tool arguments, and system prompts are never accepted by this store.
"""
from __future__ import annotations

import json
import os
import re
import tempfile
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from core.paths import memory_dir

HISTORY_PATH = memory_dir() / "conversation_history.jsonl"
MAX_TEXT_CHARS = 12_000
MAX_IMPORT_BYTES = 8 * 1024 * 1024
MAX_ARCHIVE_BYTES = 100 * 1024 * 1024
_lock = threading.RLock()
_HISTORY_STOPWORDS = frozenset({
    "a", "an", "and", "are", "as", "at", "be", "but", "by", "did", "do",
    "for", "from", "have", "how", "i", "in", "is", "it", "me", "my", "of",
    "on", "or", "our", "the", "this", "to", "was", "we", "what", "when",
    "where", "which", "who", "why", "with", "you", "your",
})


class HistoryCapacityError(ValueError):
    """The archive reached its cap; owner export/clear is needed to continue."""


def _search_tokens(text: str) -> list[str]:
    normalized = re.sub(r"[^\w]+", " ", str(text or "").casefold(), flags=re.UNICODE)
    return [word for word in normalized.split() if word and word not in _HISTORY_STOPWORDS]


_SECRET_PATTERNS = (
    re.compile(r"\bAIza[0-9A-Za-z_-]{20,}\b"),
    re.compile(r"\bsk-[A-Za-z0-9_-]{20,}\b"),
    re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}\b"),
    re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b"),
    re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/-]{8,}={0,2}"),
    re.compile(
        r"(?i)\b(?P<label>password|passwd|passcode|secret|api[ _-]?key|"
        r"access[ _-]?token|refresh[ _-]?token|auth[ _-]?token|token|otp|"
        r"verification[ _-]?code|one[ -]?time[ -]?(?:password|code))\b"
        r"\s*(?:=|:|\bis\b)\s*(?:\"[^\"]*\"|'[^']*'|[^\s,;]+)"
    ),
)


def _clean_text(text: str) -> str:
    value = str(text or "").strip()[:MAX_TEXT_CHARS]
    for pattern in _SECRET_PATTERNS:
        value = pattern.sub("[credential redacted]", value)
    return value


def _read(path: Path) -> list[dict[str, Any]]:
    if not path.exists():
        return []
    rows: list[dict[str, Any]] = []
    try:
        with path.open("r", encoding="utf-8") as stream:
            for line in stream:
                try:
                    row = json.loads(line)
                except (json.JSONDecodeError, TypeError):
                    continue
                if _valid_row(row):
                    safe = dict(row)
                    safe["text"] = _clean_text(row["text"])
                    rows.append(safe)
    except OSError:
        return []
    return rows


def _valid_row(row: Any) -> bool:
    return (isinstance(row, dict)
            and row.get("role") in {"user", "assistant"}
            and isinstance(row.get("text"), str)
            and isinstance(row.get("id"), str)
            and isinstance(row.get("conversation_id"), str))


class ConversationHistory:
    """Append-only transcript archive, with bounded listing and owner deletion."""

    def __init__(self, path: Path | str | None = None):
        self.path = Path(path) if path is not None else HISTORY_PATH

    def append(self, conversation_id: str, role: str, text: str,
               *, source: str = "live") -> dict[str, Any] | None:
        role = str(role or "").strip().lower()
        if role not in {"user", "assistant"}:
            raise ValueError("history accepts only user and assistant turns")
        conversation_id = str(conversation_id or "").strip()[:128]
        clean = _clean_text(text)
        if not conversation_id or not clean:
            return None
        row = {
            "id": uuid.uuid4().hex,
            "conversation_id": conversation_id,
            "timestamp": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "role": role,
            "source": str(source or "live")[:32],
            "text": clean,
        }
        encoded = json.dumps(row, ensure_ascii=False, separators=(",", ":"))
        with _lock:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            try:
                size = self.path.stat().st_size
            except FileNotFoundError:
                size = 0
            if size + len(encoded.encode("utf-8")) + 1 > MAX_ARCHIVE_BYTES:
                raise HistoryCapacityError(
                    "conversation history reached 100 MB; export or clear it to save more turns")
            flags = os.O_APPEND | os.O_CREAT | os.O_WRONLY
            fd = os.open(self.path, flags, 0o600)
            try:
                with os.fdopen(fd, "a", encoding="utf-8") as stream:
                    stream.write(encoded + "\n")
                    stream.flush()
                    os.fsync(stream.fileno())
            except Exception:
                # fdopen owns fd after construction.
                raise
        return row

    def list(self, *, conversation_id: str = "", limit: int = 200,
             before: str = "") -> list[dict[str, Any]]:
        limit = max(1, min(int(limit), 1000))
        with _lock:
            rows = _read(self.path)
        if conversation_id:
            rows = [r for r in rows if r["conversation_id"] == conversation_id]
        if before:
            rows = [r for r in rows if r.get("timestamp", "") < before]
        return rows[-limit:]

    def conversations(self) -> list[dict[str, Any]]:
        """Return conversation metadata without exposing message contents."""
        with _lock:
            rows = _read(self.path)
        groups: dict[str, dict[str, Any]] = {}
        for row in rows:
            group = groups.setdefault(row["conversation_id"], {
                "conversation_id": row["conversation_id"],
                "started": row.get("timestamp", ""),
                "updated": row.get("timestamp", ""),
                "message_count": 0,
                "preview": "",
            })
            group["updated"] = row.get("timestamp", group["updated"])
            group["message_count"] += 1
            if row["role"] == "user" and not group["preview"]:
                group["preview"] = row["text"][:160]
        return sorted(groups.values(), key=lambda g: g["updated"], reverse=True)

    def search(self, query: str, *, limit: int = 100) -> list[dict[str, Any]]:
        """Search saved text by phrase or overlapping query terms.

        Exact phrase matches rank highest. When wording differs, at least half
        of the meaningful query terms must occur in a turn. Results remain in
        transcript order, with better matches later so callers taking the last
        N rows retain the most useful evidence.
        """
        term = " ".join(str(query or "").casefold().split())[:120]
        if not term:
            return []
        limit = max(1, min(int(limit), 500))
        query_words = _search_tokens(term)
        if not query_words:
            query_words = [term]
        with _lock:
            rows = _read(self.path)
        ranked = []
        minimum_overlap = max(1, (len(set(query_words)) + 1) // 2)
        for index, row in enumerate(rows):
            text = row["text"].casefold()
            words = set(_search_tokens(text))
            overlap = set(query_words) & words
            exact = term in text
            if not exact and len(overlap) < minimum_overlap:
                continue
            score = len(overlap) + (len(query_words) if exact else 0)
            ranked.append((score, index, row))
        ranked.sort(key=lambda item: (item[0], item[1]))
        return [row for _score, _index, row in ranked[-limit:]]

    def delete_message(self, message_id: str) -> bool:
        return self._rewrite(lambda row: row.get("id") != str(message_id))

    def delete_conversation(self, conversation_id: str) -> int:
        conversation_id = str(conversation_id or "")
        removed = 0

        def keep(row):
            nonlocal removed
            if row.get("conversation_id") == conversation_id:
                removed += 1
                return False
            return True

        self._rewrite(keep)
        return removed

    def clear(self) -> int:
        with _lock:
            count = len(_read(self.path))
            try:
                self.path.unlink()
            except FileNotFoundError:
                pass
        return count

    def export_json(self) -> str:
        with _lock:
            rows = _read(self.path)
        return json.dumps({"schema": 1, "messages": rows}, ensure_ascii=False, indent=2)

    def export_to(self, destination: Path | str) -> Path:
        target = Path(destination)
        payload = self.export_json()
        target.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix=".history-export-", dir=str(target.parent))
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as stream:
                stream.write(payload)
                stream.flush()
                os.fsync(stream.fileno())
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, target)
        finally:
            try:
                os.unlink(tmp_name)
            except FileNotFoundError:
                pass
        return target

    def import_json(self, payload: str | bytes, *, merge: bool = True) -> int:
        raw = payload.encode("utf-8") if isinstance(payload, str) else bytes(payload)
        if len(raw) > MAX_IMPORT_BYTES:
            raise ValueError("history import exceeds the 8 MiB limit")
        try:
            data = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise ValueError("history import is not valid UTF-8 JSON") from exc
        if not isinstance(data, dict) or data.get("schema") != 1 or not isinstance(data.get("messages"), list):
            raise ValueError("history import must use schema 1 with a messages list")
        imported = []
        for row in data["messages"]:
            if not _valid_row(row):
                raise ValueError("history import contains an invalid message")
            clean = _clean_text(row["text"])
            if not clean:
                continue
            imported.append({
                "id": row["id"][:128],
                "conversation_id": row["conversation_id"][:128],
                "timestamp": str(row.get("timestamp", ""))[:40],
                "role": row["role"],
                "source": str(row.get("source", "import"))[:32],
                "text": clean,
            })
        with _lock:
            existing = _read(self.path) if merge else []
            seen = {r["id"] for r in existing}
            combined = list(existing)
            for row in imported:
                if row["id"] in seen:
                    continue
                seen.add(row["id"])
                combined.append(row)
            encoded_size = sum(len(json.dumps(row, ensure_ascii=False,
                                               separators=(",", ":")).encode("utf-8")) + 1
                               for row in combined)
            if encoded_size > MAX_ARCHIVE_BYTES:
                raise HistoryCapacityError("import would exceed the 100 MB conversation-history limit")
            self._write_all(combined)
        return max(0, len(combined) - len(existing))

    def _rewrite(self, keep) -> bool:
        with _lock:
            if not self.path.exists():
                return False
            rows = _read(self.path)
            kept = [r for r in rows if keep(r)]
            if len(kept) == len(rows):
                return False
            self._write_all(kept)
            return True

    def _write_all(self, rows: list[dict[str, Any]]) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix=".history-", suffix=".jsonl",
                                        dir=str(self.path.parent))
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as stream:
                for row in rows:
                    stream.write(json.dumps(row, ensure_ascii=False,
                                            separators=(",", ":")) + "\n")
                stream.flush()
                os.fsync(stream.fileno())
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, self.path)
        finally:
            try:
                os.unlink(tmp_name)
            except FileNotFoundError:
                pass


_default = ConversationHistory()


def append_turn(conversation_id: str, role: str, text: str,
                *, source: str = "live") -> dict[str, Any] | None:
    return _default.append(conversation_id, role, text, source=source)


def list_turns(**kwargs) -> list[dict[str, Any]]:
    return _default.list(**kwargs)


def list_conversations() -> list[dict[str, Any]]:
    return _default.conversations()


def search_history(query: str, *, limit: int = 100) -> list[dict[str, Any]]:
    return _default.search(query, limit=limit)


def delete_message(message_id: str) -> bool:
    return _default.delete_message(message_id)


def delete_conversation(conversation_id: str) -> int:
    return _default.delete_conversation(conversation_id)


def clear_history() -> int:
    return _default.clear()


def export_history(destination: Path | str | None = None) -> str | Path:
    return _default.export_to(destination) if destination is not None else _default.export_json()


def import_history(payload: str | bytes, *, merge: bool = True) -> int:
    return _default.import_json(payload, merge=merge)
