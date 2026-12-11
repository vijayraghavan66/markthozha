"""Strict, opt-in loopback HTTP transport for USB-reversed Android pairing.

This is not the Wi-Fi gateway. It binds only to 127.0.0.1, serves a fixed
allowlist of pairing and companion task routes, and starts only when the caller
passes ``enabled=True``. Module import opens no socket.
"""
from __future__ import annotations

import hashlib
import ipaddress
import json
import re
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlsplit

from core.companion.pairing import PairingError
from core.companion.development import CompanionDevelopmentError
from core.tasks.companion import CompanionTaskError, CompanionTaskExpired, CompanionTaskPending
from core.companion.conversations import (CompanionConversationError,
                                          CompanionConversationNotFound)


_MAX_BODY_BYTES = 8192
_ID32 = re.compile(r"^[0-9a-f]{32}$")
_IDEMPOTENCY_KEY = re.compile(r"^[A-Za-z0-9._~-]{16,128}$")
_STARTED_AT = time.monotonic()


class _DuplicateJsonKey(ValueError):
    pass


def _unique_object(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise _DuplicateJsonKey("duplicate JSON key")
        value[key] = item
    return value


def _string_fields(data: dict, names: set[str]) -> bool:
    return all(isinstance(data.get(name), str) for name in names)


def _response_task(task: dict, *, idempotent_replay: bool | None = None) -> dict:
    result = str(task.get("result") or task.get("result_text") or "")
    summary = result.strip().splitlines()[0][:240] if result.strip() else (
        str(task.get("summary") or task.get("current_step") or "")[:240]
        or str(task.get("state") or "Task queued")
    )
    out = {
        "task_id": str(task.get("id") or task.get("task_id") or ""),
        "state": str(task.get("state") or "unknown"),
        "summary": summary,
        "result_text": result or None,
        "result_digest": hashlib.sha256(result.encode("utf-8")).hexdigest() if result else None,
    }
    if idempotent_replay is not None:
        out["idempotent_replay"] = bool(idempotent_replay)
    return out


def _development_task(task: dict) -> dict:
    events = []
    for seq, event in enumerate(task.get("events") or [], 1):
        if not isinstance(event, dict):
            continue
        text = str(event.get("message") or "")[:500]
        at = event.get("at", "")
        if isinstance(at, (int, float)):
            at = datetime.fromtimestamp(float(at), timezone.utc).isoformat().replace("+00:00", "Z")
        events.append({"seq": seq, "event_type": "progress", "created_at": str(at),
                       "message": text, "payload": {"step": text}})
    projected = {
        "id": task.get("task_id", ""),
        "state": task.get("state", "unknown"),
        "title": task.get("project_name", "Codex project"),
        "current_step": events[-1]["message"] if events else "",
        "created_at": task.get("created_at", ""),
        "result": task.get("result_text") or "",
        "report_available": bool(task.get("files")),
        "events": events[-50:],
    }
    if "idempotent_replay" in task:
        projected["idempotent_replay"] = bool(task["idempotent_replay"])
    return projected


def _handler(authority, task_adapter, development_adapter=None, conversation_adapter=None):
    class CompanionHandler(BaseHTTPRequestHandler):
        server_version = "ThozhaCompanion/1"
        sys_version = ""

        def setup(self):
            super().setup()
            self.connection.settimeout(self.server.request_timeout)

        def log_message(self, _fmt, *_args):
            # Do not log paths, peer data, or headers; Authorization is never logged.
            return

        def _send(self, code: int, value: dict):
            body = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

        def _error(self, code: int, message: str):
            self._send(code, {"error": message})

        def _json(self, *, allow_empty: bool = False) -> dict:
            if self.headers.get("Transfer-Encoding"):
                raise ValueError("transfer encoding is not supported")
            content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
            if content_type != "application/json":
                raise ValueError("content type must be application/json")
            raw_length = self.headers.get("Content-Length", "")
            if not raw_length.isdigit():
                raise ValueError("a valid content length is required")
            length = int(raw_length)
            if length > _MAX_BODY_BYTES or (length == 0 and not allow_empty):
                raise ValueError("request body is empty or exceeds the size limit")
            raw = self.rfile.read(length)
            if len(raw) != length:
                raise ValueError("request body was incomplete")
            if not raw and allow_empty:
                return {}
            try:
                value = json.loads(raw.decode("utf-8"), object_pairs_hook=_unique_object)
            except Exception:
                raise ValueError("request body is not valid JSON") from None
            if not isinstance(value, dict):
                raise ValueError("request body must be a JSON object")
            return value

        def _principal(self):
            header = self.headers.get("Authorization", "")
            scheme, _, token = header.partition(" ")
            if scheme.lower() != "bearer" or not token or token.strip() != token:
                return None
            return authority.authenticate(token)

        def _require_principal(self):
            principal = self._principal()
            if principal is None:
                self._error(401, "paired device authentication is required")
            return principal

        def _conversation_ready(self, principal) -> bool:
            if conversation_adapter is None:
                self._error(503, "conversation sync is unavailable")
                return False
            if "assistant" not in principal.scopes:
                self._error(403, "this paired device has no assistant capability")
                return False
            return True

        def _conversation_get(self, principal, parts, query_text):
            if not self._conversation_ready(principal):
                return None
            try:
                query = parse_qs(query_text, strict_parsing=True) if query_text else {}
                if parts == ["v1", "jarvis", "context", "instructions"] and not query:
                    return self._send(200, conversation_adapter.instructions())
                if parts == ["v1", "jarvis", "conversations"]:
                    if set(query) - {"archived"}:
                        return self._error(400, "unsupported conversation query parameter")
                    archived = (query.get("archived") or ["false"])[0] == "true"
                    return self._send(200, conversation_adapter.list(archived=archived))
                if len(parts) == 5 and parts[4] == "messages":
                    if set(query) - {"after", "limit"}:
                        return self._error(400, "unsupported message query parameter")
                    after = (query.get("after") or [""])[0]
                    if after and not _ID32.fullmatch(after):
                        return self._error(400, "message cursor is invalid")
                    try:
                        limit = int((query.get("limit") or ["50"])[0])
                    except ValueError:
                        return self._error(400, "limit must be a number")
                    return self._send(200, conversation_adapter.messages(parts[3], after=after, limit=limit))
                return self._error(404, "route not found")
            except CompanionConversationNotFound:
                return self._error(404, "conversation not found")
            except CompanionConversationError as exc:
                return self._error(400, str(exc))

        def _conversation_post(self, principal, parts, query_text):
            if query_text:
                return self._error(400, "unsupported query parameter")
            if not self._conversation_ready(principal):
                return None
            data = self._json()
            try:
                if parts == ["v1", "jarvis", "conversations"]:
                    if set(data) - {"title", "idempotency_key"} or "idempotency_key" not in data:
                        return self._error(400, "conversation request fields are invalid")
                    if not _string_fields(data, set(data)) or not _IDEMPOTENCY_KEY.fullmatch(data["idempotency_key"]):
                        return self._error(400, "conversation request fields have invalid types")
                    return self._send(201, conversation_adapter.create(
                        principal.device_id, data["idempotency_key"], data.get("title", "")))
                if len(parts) == 5 and parts[4] == "messages":
                    if set(data) != {"text", "idempotency_key"} or not _string_fields(data, set(data)):
                        return self._error(400, "message request fields are invalid")
                    if not _IDEMPOTENCY_KEY.fullmatch(data["idempotency_key"]):
                        return self._error(400, "idempotency key is invalid")
                    result = conversation_adapter.send(
                        principal.device_id, parts[3], data["idempotency_key"], data["text"])
                    return self._send(202, result)
                return self._error(404, "route not found")
            except CompanionConversationNotFound:
                return self._error(404, "conversation not found")
            except CompanionConversationError as exc:
                return self._error(400, str(exc))

        @staticmethod
        def _segments(path: str) -> list[str]:
            if "%" in path or "\\" in path:
                return []
            return path.strip("/").split("/")

        def do_GET(self):
            target = urlsplit(self.path)
            path = target.path
            parts = self._segments(path)
            try:
                if len(parts) == 5 and parts[:3] == ["v1", "jarvis", "pair"] and parts[3] == "status":
                    return self._send(200, authority.status(parts[4]))

                principal = self._require_principal()
                if principal is None:
                    return
                if parts == ["v1", "jarvis", "system", "info"]:
                    try:
                        import psutil
                        uptime = max(0, int(time.time() - psutil.boot_time()))
                    except Exception:
                        uptime = max(0, int(time.monotonic() - _STARTED_AT))
                    checked = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
                    try:
                        battery = psutil.sensors_battery()
                        battery_percent = int(battery.percent) if battery is not None else None
                        charging = bool(battery.power_plugged) if battery is not None else None
                    except Exception:
                        battery_percent, charging = None, None
                    return self._send(200, {
                        "online": True,
                        "battery_percent": battery_percent,
                        "charging": charging,
                        "uptime_seconds": uptime,
                        "uptime": f"{uptime // 3600:02d}:{(uptime % 3600) // 60:02d}:{uptime % 60:02d}",
                        "checked_at": checked,
                    })
                if parts[:3] == ["v1", "jarvis", "conversations"] or parts[:3] == ["v1", "jarvis", "context"]:
                    return self._conversation_get(principal, parts, target.query)
                if parts == ["v1", "jarvis", "tasks"]:
                    query = parse_qs(target.query, strict_parsing=True) if target.query else {}
                    if set(query) - {"state", "limit"}:
                        return self._error(400, "unsupported task query parameter")
                    state = (query.get("state") or ["active"])[0]
                    limit = (query.get("limit") or ["100"])[0]
                    try:
                        bounded = max(1, min(100, int(limit)))
                    except (TypeError, ValueError):
                        bounded = 100
                    rows = task_adapter.list(principal.device_id, state=state, limit=bounded)
                    if development_adapter is not None:
                        rows += [_development_task(row) for row in development_adapter.list_for_device(
                            principal.device_id, authorized_scopes=principal.scopes,
                            state=state, limit=bounded)]
                    rows.sort(key=lambda row: str(row.get("created_at") or ""), reverse=True)
                    return self._send(200, {"tasks": rows[:bounded]})
                if len(parts) == 4 and parts[:3] == ["v1", "jarvis", "tasks"]:
                    task = None
                    if development_adapter is not None:
                        task = development_adapter.get(principal.device_id, parts[3])
                        if task is not None:
                            task = _development_task(task)
                    if task is None:
                        task = task_adapter.get_task(principal.device_id, parts[3])
                    if task is None:
                        return self._error(404, "task not found")
                    return self._send(200, {"task": task, "events": task.get("events", [])})
                if len(parts) == 4 and parts[:3] == ["v1", "jarvis", "link"] and parts[3] == "tasks":
                    if target.query not in ("", "mode=async"):
                        return self._error(400, "unsupported task mode")
                    return self._error(405, "method not allowed")
                if (len(parts) == 5 and parts[:3] == ["v1", "jarvis", "link"]
                        and parts[3] == "tasks" and _IDEMPOTENCY_KEY.fullmatch(parts[4])):
                    if target.query:
                        return self._error(400, "unsupported task status query parameter")
                    task = None
                    if development_adapter is not None:
                        task = development_adapter.get_by_idempotency(
                            principal.device_id, parts[4], authorized_scopes=principal.scopes)
                    if task is None:
                        task = task_adapter.get(principal.device_id, parts[4])
                    if task is None:
                        return self._error(404, "task not found")
                    return self._send(200, _response_task(task))
                return self._error(404, "route not found")
            except PairingError as exc:
                return self._error(400, str(exc))
            except CompanionTaskExpired:
                return self._error(410, "task history expired")
            except CompanionTaskPending:
                return self._error(409, "task submission is still being committed")
            except CompanionTaskError as exc:
                return self._error(422, str(exc))
            except CompanionDevelopmentError as exc:
                message = str(exc)
                code = 403 if ("capability" in message or "authorized" in message) else 422
                return self._error(code, message)
            except ValueError as exc:
                return self._error(400, str(exc))
            except TimeoutError:
                return self._error(408, "request timed out")
            except Exception:
                return self._error(500, "companion request failed")

        def do_POST(self):
            target = urlsplit(self.path)
            path = target.path
            parts = self._segments(path)
            try:
                if path == "/v1/jarvis/pair/complete":
                    data = self._json()
                    if set(data) != {"invitation_id", "device_name", "public_key", "signature"}:
                        return self._error(400, "pairing request fields are invalid")
                    if not _string_fields(data, set(data)):
                        return self._error(400, "pairing request fields must be strings")
                    return self._send(202, authority.complete_pairing(
                        data["invitation_id"], data["device_name"], data["public_key"], data["signature"]))
                if path == "/v1/jarvis/pair/claim":
                    data = self._json()
                    if set(data) != {"invitation_id", "signature"}:
                        return self._error(400, "claim request fields are invalid")
                    if not _string_fields(data, set(data)):
                        return self._error(400, "claim request fields must be strings")
                    return self._send(200, authority.claim(data["invitation_id"], data["signature"]))

                principal = self._require_principal()
                if principal is None:
                    return
                if parts[:3] == ["v1", "jarvis", "conversations"]:
                    return self._conversation_post(principal, parts, target.query)
                if parts == ["v1", "jarvis", "link", "tasks"]:
                    if target.query not in ("", "mode=async"):
                        return self._error(400, "unsupported task mode")
                    data = self._json()
                    allowed = {"objective", "capability_scope", "idempotency_key", "requester_device_id",
                               "conversation_id"}
                    required = {"objective", "capability_scope", "idempotency_key", "requester_device_id"}
                    if set(data) - allowed or not required.issubset(data):
                        return self._error(400, "task request fields are invalid")
                    if not _string_fields(data, required - {"capability_scope"}) or (
                            "conversation_id" in data and not isinstance(data["conversation_id"], str)):
                        return self._error(400, "task request fields have invalid types")
                    if data["requester_device_id"] != principal.device_id:
                        return self._error(403, "request device does not match the paired identity")
                    scopes = data["capability_scope"]
                    if (not isinstance(scopes, list) or not scopes
                            or any(not isinstance(scope, str) or scope not in (
                                "read_only", "assistant", "development")
                                   for scope in scopes)):
                        return self._error(403, "requested task capabilities are not allowed")
                    conversation_id = data.get("conversation_id")
                    if conversation_id is not None and not _ID32.fullmatch(str(conversation_id)):
                        return self._error(400, "conversation identity is invalid")
                    if conversation_id:
                        return self._error(422, "continuing an Android chat as a background task is not supported; submit a standalone task")
                    if "development" in scopes:
                        if "development" not in principal.scopes:
                            return self._error(403, "this paired device has no development capability")
                        if development_adapter is None:
                            return self._error(503, "the Codex development service is unavailable")
                        task = development_adapter.submit(
                            principal.device_id, data["idempotency_key"], data["objective"],
                            authorized_scopes=principal.scopes,
                        )
                        return self._send(202, _response_task(
                            task, idempotent_replay=bool(task.get("idempotent_replay"))))
                    agent = "researcher" if set(scopes) == {"read_only"} else "general"
                    task = task_adapter.submit(
                        principal.device_id, data["idempotency_key"], data["objective"], agent)
                    return self._send(202, _response_task(
                        task, idempotent_replay=bool(task.get("idempotent_replay"))))
                if (len(parts) == 6 and parts[:3] == ["v1", "jarvis", "link"]
                        and parts[3] == "tasks" and _IDEMPOTENCY_KEY.fullmatch(parts[4])
                        and parts[5] == "cancel"):
                    if self._json(allow_empty=True):
                        return self._error(400, "cancel request body must be empty")
                    task = None
                    if development_adapter is not None:
                        task = development_adapter.cancel_by_idempotency(
                            principal.device_id, parts[4], authorized_scopes=principal.scopes)
                    if task is None:
                        task = task_adapter.cancel(principal.device_id, parts[4])
                    if task is None:
                        return self._error(404, "task not found")
                    return self._send(200, _response_task(task))
                return self._error(404, "route not found")
            except PairingError as exc:
                return self._error(400, str(exc))
            except CompanionTaskExpired:
                return self._error(410, "task history expired")
            except CompanionTaskPending:
                return self._error(409, "task submission is still being committed")
            except CompanionTaskError as exc:
                return self._error(422, str(exc))
            except CompanionDevelopmentError as exc:
                message = str(exc)
                code = 403 if ("capability" in message or "authorized" in message) else 422
                return self._error(code, message)
            except ValueError as exc:
                return self._error(400, str(exc))
            except TimeoutError:
                return self._error(408, "request timed out")
            except Exception:
                return self._error(500, "companion request failed")

        def _method_not_allowed(self):
            self._error(405, "method not allowed")

        do_PUT = _method_not_allowed
        do_PATCH = _method_not_allowed
        do_DELETE = _method_not_allowed
        do_OPTIONS = _method_not_allowed

    return CompanionHandler


class RunningCompanionServer:
    """Handle for an explicitly started loopback server."""

    def __init__(self, server: HTTPServer):
        self.server = server
        self.thread = threading.Thread(target=server.serve_forever, name="companion-loopback", daemon=True)
        self.thread.start()

    @property
    def address(self) -> tuple[str, int]:
        host, port = self.server.server_address[:2]
        return str(host), int(port)

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5.0)


def start_companion_http_server(authority, task_adapter, *, enabled: bool = False,
                                development_adapter=None, conversation_adapter=None,
                                host: str = "127.0.0.1", port: int = 8765,
                                request_timeout: float = 5.0) -> RunningCompanionServer | None:
    """Start only after an explicit opt-in; never bind to a non-loopback host."""
    if not enabled:
        return None
    try:
        parsed_ip = ipaddress.ip_address(host)
    except ValueError:
        raise ValueError("companion USB server host must be the IPv4 loopback address") from None
    if parsed_ip != ipaddress.ip_address("127.0.0.1"):
        raise ValueError("companion USB server binds only to 127.0.0.1")
    if isinstance(port, bool) or int(port) != port or not 0 <= int(port) <= 65535:
        raise ValueError("companion USB server port is invalid")
    if (isinstance(request_timeout, bool) or not isinstance(request_timeout, (int, float))
            or not 0.1 <= float(request_timeout) <= 30.0):
        raise ValueError("companion request timeout must be 0.1 to 30 seconds")
    server = HTTPServer(("127.0.0.1", int(port)),
                        _handler(authority, task_adapter, development_adapter,
                                 conversation_adapter))
    server.request_timeout = float(request_timeout)
    server.timeout = 1.0
    return RunningCompanionServer(server)
