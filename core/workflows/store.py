"""Persistent, typed workflows that require owner review before they run.

Workflows are deliberately data, not shell commands or prompt fragments. Each
step names one narrowly allowlisted Mark action with validated arguments. A
changed workflow returns to draft so the owner reviews the new exact behavior.
"""
from __future__ import annotations

import copy
import platform
import re
import secrets
import threading
import time
from pathlib import Path
from typing import Any

from core.tasks.store import read_json, write_json

MAX_WORKFLOWS = 100
MAX_STEPS = 12
MAX_REVISIONS = 20
MAX_TEXT = 120
_STORE_LOCK = threading.RLock()
_RUNNING: set[str] = set()


class WorkflowError(ValueError):
    """A rejected or unavailable workflow operation."""


def normalize_trigger(value: str) -> str:
    text = re.sub(r"[^\w\s-]", " ", str(value or "").casefold(), flags=re.UNICODE)
    return " ".join(text.split())[:MAX_TEXT]


def validate_steps(steps: Any) -> list[dict]:
    if not isinstance(steps, list) or not 1 <= len(steps) <= MAX_STEPS:
        raise WorkflowError(f"a workflow needs 1 to {MAX_STEPS} typed steps")
    clean = []
    for index, row in enumerate(steps, 1):
        if not isinstance(row, dict):
            raise WorkflowError(f"step {index} must be an object")
        tool = str(row.get("tool") or "").strip()
        args = row.get("parameters")
        if not isinstance(args, dict):
            raise WorkflowError(f"step {index} needs a parameters object")
        if tool == "open_app":
            if set(args) != {"app_name"}:
                raise WorkflowError(f"step {index} open_app accepts only app_name")
            app_name = " ".join(str(args.get("app_name") or "").split())
            if not app_name or len(app_name) > 100 or any(ord(c) < 32 for c in app_name):
                raise WorkflowError(f"step {index} needs a valid application name")
            normalized = {"app_name": app_name}
        elif tool == "window_control":
            if set(args) - {"action", "app", "monitor"}:
                raise WorkflowError(f"step {index} window_control has unsupported fields")
            action = str(args.get("action") or "").strip().lower()
            if action not in {"maximize", "minimize", "restore", "snap_left", "snap_right",
                              "center", "left_half", "right_half"}:
                raise WorkflowError(f"step {index} window action is not in the safe allowlist")
            app = " ".join(str(args.get("app") or "").split())[:100]
            monitor = str(args.get("monitor") or "").strip()[:32]
            normalized = {"action": action, "app": app, "monitor": monitor}
        else:
            raise WorkflowError(f"step {index} tool is not allowed in a reviewed workflow")
        clean.append({"tool": tool, "parameters": normalized})
    return clean


class WorkflowStore:
    def __init__(self, path: str | Path, *, clock=time.time):
        self.path = Path(path)
        self._clock = clock
        # All instances in this process share the lock because the UI, action
        # dispatcher, and live exact-phrase path each create a store object.
        self._lock = _STORE_LOCK
        self._running = _RUNNING

    def _load(self) -> dict:
        data = read_json(self.path, None)
        if not isinstance(data, dict) or data.get("schema") != 1:
            return {"schema": 1, "workflows": []}
        workflows = data.get("workflows")
        if not isinstance(workflows, list):
            return {"schema": 1, "workflows": []}
        return {"schema": 1, "workflows": workflows[:MAX_WORKFLOWS]}

    def _save(self, data: dict) -> None:
        write_json(self.path, data)
        try:
            self.path.chmod(0o600)
        except OSError:
            pass

    def list(self, *, include_disabled: bool = True) -> list[dict]:
        with self._lock:
            rows = self._load()["workflows"]
            return [copy.deepcopy(row) for row in rows
                    if include_disabled or row.get("enabled")]

    def get(self, workflow_id: str) -> dict | None:
        with self._lock:
            row = self._find(self._load(), workflow_id)
            return copy.deepcopy(row) if row else None

    @staticmethod
    def _find(data: dict, workflow_id: str) -> dict | None:
        return next((row for row in data["workflows"]
                     if row.get("id") == str(workflow_id)), None)

    def create_draft(self, name: str, trigger: str, steps: Any) -> dict:
        name = " ".join(str(name or "").split())[:MAX_TEXT]
        trigger = " ".join(str(trigger or "").split())[:MAX_TEXT]
        norm = normalize_trigger(trigger)
        clean_steps = validate_steps(steps)
        if not name or not norm:
            raise WorkflowError("workflow name and exact trigger are required")
        with self._lock:
            data = self._load()
            if len(data["workflows"]) >= MAX_WORKFLOWS:
                raise WorkflowError("the workflow limit has been reached")
            if any(normalize_trigger(row.get("trigger", "")) == norm
                   and row.get("state") != "deleted" for row in data["workflows"]):
                raise WorkflowError("that trigger already belongs to a workflow")
            now = self._clock()
            row = {
                "id": "wf_" + secrets.token_hex(6), "name": name,
                "trigger": trigger, "normalized_trigger": norm,
                "actions": clean_steps, "state": "draft", "enabled": False,
                "platforms": [platform.system()],
                "required_capabilities": sorted({
                    "application_launch" if step["tool"] == "open_app" else "window_management"
                    for step in clean_steps
                }),
                "version": 1, "versions": [], "created": now, "updated": now,
                "runs": 0, "last_run": 0.0, "last_result": "",
            }
            row["versions"].append(self._snapshot(row))
            data["workflows"].append(row)
            self._save(data)
            return copy.deepcopy(row)

    @staticmethod
    def _snapshot(row: dict) -> dict:
        return {"version": row.get("version", 1), "name": row["name"],
                "trigger": row["trigger"], "actions": copy.deepcopy(row["actions"]),
                "saved": row.get("updated", 0)}

    def update_draft(self, workflow_id: str, *, name: str | None = None,
                     trigger: str | None = None, steps: Any = None) -> dict:
        with self._lock:
            data = self._load()
            row = self._find(data, workflow_id)
            if row is None:
                raise WorkflowError("no workflow has that id")
            updated_name = " ".join(str(name if name is not None else row["name"]).split())[:MAX_TEXT]
            updated_trigger = " ".join(str(trigger if trigger is not None else row["trigger"]).split())[:MAX_TEXT]
            norm = normalize_trigger(updated_trigger)
            if not updated_name or not norm:
                raise WorkflowError("workflow name and exact trigger are required")
            if any(other is not row and normalize_trigger(other.get("trigger", "")) == norm
                   and other.get("state") != "deleted" for other in data["workflows"]):
                raise WorkflowError("that trigger already belongs to another workflow")
            clean_steps = validate_steps(steps) if steps is not None else copy.deepcopy(row["actions"])
            if (updated_name, updated_trigger, clean_steps) == (
                    row["name"], row["trigger"], row["actions"]):
                return copy.deepcopy(row)
            row["enabled"] = False
            row["state"] = "draft"
            row["name"] = updated_name
            row["trigger"] = updated_trigger
            row["normalized_trigger"] = norm
            row["actions"] = clean_steps
            row["version"] = int(row.get("version", 1)) + 1
            row["updated"] = self._clock()
            row["required_capabilities"] = sorted({
                "application_launch" if step["tool"] == "open_app" else "window_management"
                for step in clean_steps
            })
            row.setdefault("versions", []).append(self._snapshot(row))
            row["versions"] = row["versions"][-MAX_REVISIONS:]
            self._save(data)
            return copy.deepcopy(row)

    def review(self, workflow_id: str, approved: bool) -> dict:
        with self._lock:
            data = self._load()
            row = self._find(data, workflow_id)
            if row is None:
                raise WorkflowError("no workflow has that id")
            if approved:
                clean = validate_steps(row.get("actions"))
                if clean != row.get("actions"):
                    raise WorkflowError("stored steps changed; edit and review the exact draft again")
            row["enabled"] = bool(approved)
            row["state"] = "enabled" if approved else "disabled"
            row["updated"] = self._clock()
            self._save(data)
            return copy.deepcopy(row)

    def delete(self, workflow_id: str) -> bool:
        with self._lock:
            data = self._load()
            before = len(data["workflows"])
            data["workflows"] = [row for row in data["workflows"]
                                 if row.get("id") != str(workflow_id)]
            if len(data["workflows"]) == before:
                return False
            self._save(data)
            return True

    def match(self, utterance: str) -> dict | None:
        norm = normalize_trigger(utterance)
        if not norm:
            return None
        with self._lock:
            matches = [row for row in self._load()["workflows"]
                       if row.get("enabled") and row.get("normalized_trigger") == norm]
            return copy.deepcopy(matches[0]) if len(matches) == 1 else None

    def run(self, workflow_id: str, dispatcher) -> dict:
        with self._lock:
            if workflow_id in self._running:
                raise WorkflowError("that workflow is already running")
            data = self._load()
            row = self._find(data, workflow_id)
            if row is None or not row.get("enabled"):
                raise WorkflowError("workflow is missing or has not been approved")
            clean_steps = validate_steps(row.get("actions"))
            if clean_steps != row.get("actions"):
                raise WorkflowError("stored steps changed; disable and review the workflow again")
            if platform.system() not in row.get("platforms", []):
                raise WorkflowError("workflow was reviewed for a different platform")
            self._running.add(workflow_id)
        results = []
        verified = False
        dispatched = False
        try:
            for index, step in enumerate(clean_steps, 1):
                result = dispatcher(step["tool"], copy.deepcopy(step["parameters"]))
                result_text = str(result or "")[:500]
                match = re.search(r"(?:^|\s)status=(done|started|unverified|failed|ask)(?:\s|$)",
                                  result_text)
                status = match.group(1) if match else "unverified"
                results.append({"step": index, "tool": step["tool"], "status": status,
                                "result": result_text})
                if status in ("failed", "ask") or result_text.startswith("FAILED:"):
                    break
            dispatched = (len(results) == len(clean_steps)
                          and all(item["status"] not in ("failed", "ask") for item in results))
            verified = dispatched and all(item["status"] == "done" for item in results)
        finally:
            with self._lock:
                self._running.discard(workflow_id)
                data = self._load()
                current = self._find(data, workflow_id)
                if current is not None:
                    current["runs"] = int(current.get("runs", 0)) + 1
                    current["last_run"] = self._clock()
                    current["last_result"] = ("verified" if verified else
                                               "dispatched; result unverified" if dispatched else
                                               "stopped after a failed step")
                    self._save(data)
        return {"id": workflow_id, "name": row["name"],
                "completed": verified, "dispatched": dispatched, "verified": verified,
                "results": results, "failure_handling": "stopped at first failed step"}
