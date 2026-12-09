"""Persistent, typed workflows that require owner review before they run.

Workflows are deliberately data, not shell commands or prompt fragments. Each
step names one narrowly allowlisted Mark action with validated arguments. A
changed workflow returns to draft so the owner reviews the new exact behavior.
"""
from __future__ import annotations

import copy
import hashlib
import json
import platform
import re
import secrets
import threading
import time
from types import MappingProxyType
from urllib.parse import urlsplit
from pathlib import Path
from typing import Any, Literal, Mapping, TypeAlias

from core.tasks.store import read_json, write_json

MAX_WORKFLOWS = 100
MAX_STEPS = 12
MAX_REVISIONS = 20
MAX_TEXT = 120
MAX_INSTRUCTIONS = 4000
SkillType: TypeAlias = Literal[
    "instructional", "deterministic_local", "multi_step_workflow", "research",
    "development", "native_desktop", "agent_based",
]
Capability: TypeAlias = Literal["application_launch", "window_management"]

SKILL_TYPES: frozenset[SkillType] = frozenset({
    "instructional", "deterministic_local", "multi_step_workflow", "research",
    "development", "native_desktop", "agent_based",
})
EXECUTABLE_SKILL_TYPES = frozenset({
    "deterministic_local", "multi_step_workflow", "native_desktop",
})
PROVENANCE_ORIGINS = frozenset({
    "user_authored", "user_demonstration", "conversation", "imported",
    "legacy_reviewed", "generated_suggestion",
})
CAPABILITY_REGISTRY: Mapping[Capability, frozenset[str]] = MappingProxyType({
    "application_launch": frozenset({"open_app"}),
    "window_management": frozenset({"window_control"}),
})
_TOOL_CAPABILITIES: Mapping[str, Capability] = MappingProxyType({
    tool: capability for capability, tools in CAPABILITY_REGISTRY.items()
    for tool in tools
})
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


def _clean_text(value: Any, name: str, maximum: int, *, required: bool = False) -> str:
    raw = str(value or "")
    if any(ord(char) < 32 for char in raw):
        raise WorkflowError(f"{name} contains control characters")
    text = " ".join(raw.split())
    if len(text) > maximum:
        raise WorkflowError(f"{name} is too long or contains control characters")
    if required and not text:
        raise WorkflowError(f"{name} is required")
    return text


def _normalize_provenance(value: Any = None) -> dict:
    if value is None:
        value = {"origin": "user_authored", "source": "owner"}
    if not isinstance(value, dict) or set(value) - {"origin", "source", "revision", "license"}:
        raise WorkflowError("provenance must use only origin, source, revision, and license fields")
    origin = str(value.get("origin") or "").strip().lower()
    if origin not in PROVENANCE_ORIGINS:
        raise WorkflowError("provenance origin is not in the allowlist")
    result = {"origin": origin}
    for field, limit in (("source", 160), ("revision", 80), ("license", 100)):
        if field in value:
            result[field] = _clean_text(value[field], f"provenance {field}", limit,
                                        required=origin == "imported")
    if origin == "imported" and not all(result.get(key) for key in ("source", "revision", "license")):
        raise WorkflowError("imported skills need source, pinned revision, and license provenance")
    source = result.get("source", "")
    if origin == "imported":
        parsed = urlsplit(source)
        if (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password
                or parsed.query or parsed.fragment):
            raise WorkflowError("imported source must be an HTTPS URL without credentials or query data")
    elif source and not re.fullmatch(r"[A-Za-z0-9_.:-]{1,160}", source):
        raise WorkflowError("non-import provenance source must be a non-sensitive identifier")
    return result


def _capabilities_for_steps(steps: list[dict]) -> list[str]:
    return sorted({_TOOL_CAPABILITIES[step["tool"]] for step in steps})


def _validate_declared_capabilities(value: Any, derived: list[str]) -> list[str]:
    if value is None:
        return list(derived)
    if not isinstance(value, list) or any(not isinstance(item, str) for item in value):
        raise WorkflowError("required capabilities must be a list of registered capability names")
    declared = sorted(set(value))
    known = set(CAPABILITY_REGISTRY)
    if set(declared) - known:
        raise WorkflowError("required capability is not registered")
    if declared != derived:
        raise WorkflowError("required capabilities must exactly match the typed steps")
    return declared


def _approval_manifest(row: dict) -> dict:
    """Fields the owner reviewed; hash them again before any dispatch."""
    return {
        "id": row.get("id"), "name": row.get("name"), "trigger": row.get("trigger"),
        "normalized_trigger": row.get("normalized_trigger"),
        "skill_type": row.get("skill_type"), "instructions": row.get("instructions", ""),
        "actions": row.get("actions", []), "platforms": row.get("platforms", []),
        "required_capabilities": row.get("required_capabilities", []),
        "provenance": row.get("provenance", {}), "version": row.get("version", 1),
    }


def _manifest_digest(row: dict) -> str:
    encoded = json.dumps(_approval_manifest(row), ensure_ascii=False,
                         sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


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
        clean_rows = []
        for raw in workflows[:MAX_WORKFLOWS]:
            if not isinstance(raw, dict):
                continue
            row = copy.deepcopy(raw)
            # Preserve old schema-1 workflows. A previously enabled, valid
            # record is migrated as previously reviewed; it receives the new
            # manifest binding on first read/save without being re-enabled.
            row.setdefault("skill_type", "deterministic_local")
            row.setdefault("instructions", "")
            row.setdefault("provenance", {
                "origin": "legacy_reviewed" if row.get("enabled") else "user_authored",
                "source": "legacy_workflow_store",
            })
            try:
                valid_steps = validate_steps(row.get("actions"))
                derived = _capabilities_for_steps(valid_steps)
                row.setdefault("required_capabilities", derived)
                if row.get("enabled") and not row.get("approval_manifest"):
                    if row.get("required_capabilities") == derived:
                        row["approval_manifest"] = {
                            "digest": _manifest_digest(row), "reviewed_at": row.get("updated", 0),
                            "legacy_migrated": True,
                        }
            except WorkflowError:
                # Leave invalid persisted records intact so review/run can
                # surface a useful refusal instead of silently rewriting them.
                pass
            row.setdefault("approval_manifest", None)
            clean_rows.append(row)
        return {"schema": 1, "workflows": clean_rows}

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
        """Backward-compatible constructor for a deterministic local workflow."""
        return self.create_skill_draft(name, trigger, "deterministic_local", steps,
                                       {"origin": "conversation", "source": "reviewed_workflow"})

    def create_skill_draft(self, name: str, trigger: str, skill_type: str,
                           steps: Any = None, provenance: Any = None, *,
                           instructions: str = "",
                           required_capabilities: Any = None) -> dict:
        """Create a reviewed-skill record without granting capabilities.

        Executable types accept only current typed actions. Other types are
        informational proposals and must contain instructions but no actions;
        approving them records review but does not enable execution.
        """
        name = _clean_text(name, "skill name", MAX_TEXT, required=True)
        trigger = _clean_text(trigger, "skill trigger", MAX_TEXT, required=True)
        norm = normalize_trigger(trigger)
        kind = str(skill_type or "").strip().lower()
        if kind not in SKILL_TYPES:
            raise WorkflowError("skill type is not in the registered taxonomy")
        source = _normalize_provenance(provenance)
        instructions = _clean_text(instructions, "skill instructions", MAX_INSTRUCTIONS)
        if kind in EXECUTABLE_SKILL_TYPES:
            clean_steps = validate_steps(steps)
            if instructions:
                raise WorkflowError("executable skills store behavior as typed steps, not instructions")
        else:
            if steps not in (None, [], ()):
                raise WorkflowError("proposal-only skill types cannot contain executable steps")
            if not instructions:
                raise WorkflowError("proposal-only skills need a bounded instruction description")
            clean_steps = []
        derived = _capabilities_for_steps(clean_steps)
        capabilities = _validate_declared_capabilities(required_capabilities, derived)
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
                "skill_type": kind, "instructions": instructions,
                "provenance": source,
                "actions": clean_steps, "state": "draft", "enabled": False,
                "platforms": [platform.system()],
                "required_capabilities": capabilities, "approval_manifest": None,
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
                "trigger": row["trigger"], "skill_type": row.get("skill_type", "deterministic_local"),
                "instructions": row.get("instructions", ""),
                "actions": copy.deepcopy(row["actions"]),
                "platforms": copy.deepcopy(row.get("platforms", [])),
                "required_capabilities": copy.deepcopy(row.get("required_capabilities", [])),
                "provenance": copy.deepcopy(row.get("provenance", {})),
                "saved": row.get("updated", 0)}

    def update_draft(self, workflow_id: str, *, name: str | None = None,
                     trigger: str | None = None, steps: Any = None,
                     skill_type: str | None = None, provenance: Any = None,
                     instructions: str | None = None,
                     required_capabilities: Any = None) -> dict:
        with self._lock:
            data = self._load()
            row = self._find(data, workflow_id)
            if row is None:
                raise WorkflowError("no workflow has that id")
            updated_name = _clean_text(name if name is not None else row["name"],
                                       "skill name", MAX_TEXT, required=True)
            updated_trigger = _clean_text(trigger if trigger is not None else row["trigger"],
                                          "skill trigger", MAX_TEXT, required=True)
            norm = normalize_trigger(updated_trigger)
            if any(other is not row and normalize_trigger(other.get("trigger", "")) == norm
                   and other.get("state") != "deleted" for other in data["workflows"]):
                raise WorkflowError("that trigger already belongs to another workflow")
            kind = str(skill_type if skill_type is not None else
                       row.get("skill_type", "deterministic_local")).strip().lower()
            if kind not in SKILL_TYPES:
                raise WorkflowError("skill type is not in the registered taxonomy")
            source = _normalize_provenance(provenance if provenance is not None else row.get("provenance"))
            instruction_text = _clean_text(instructions if instructions is not None else
                                            row.get("instructions", ""),
                                            "skill instructions", MAX_INSTRUCTIONS)
            raw_steps = steps if steps is not None else row.get("actions")
            if kind in EXECUTABLE_SKILL_TYPES:
                clean_steps = validate_steps(raw_steps)
                if instruction_text:
                    raise WorkflowError("executable skills store behavior as typed steps, not instructions")
            else:
                if raw_steps not in (None, [], ()):
                    raise WorkflowError("proposal-only skill types cannot contain executable steps")
                if not instruction_text:
                    raise WorkflowError("proposal-only skills need a bounded instruction description")
                clean_steps = []
            capabilities = _validate_declared_capabilities(
                required_capabilities, _capabilities_for_steps(clean_steps))
            new_fields = (updated_name, updated_trigger, clean_steps, kind,
                          instruction_text, source, capabilities)
            old_fields = (row["name"], row["trigger"], row["actions"],
                          row.get("skill_type", "deterministic_local"),
                          row.get("instructions", ""), row.get("provenance", {}),
                          row.get("required_capabilities", []))
            if new_fields == old_fields:
                return copy.deepcopy(row)
            row["enabled"] = False
            row["state"] = "draft"
            row["name"] = updated_name
            row["trigger"] = updated_trigger
            row["normalized_trigger"] = norm
            row["actions"] = clean_steps
            row["skill_type"] = kind
            row["instructions"] = instruction_text
            row["provenance"] = source
            row["approval_manifest"] = None
            row["version"] = int(row.get("version", 1)) + 1
            row["updated"] = self._clock()
            row["required_capabilities"] = capabilities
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
                kind = row.get("skill_type", "deterministic_local")
                if kind not in SKILL_TYPES:
                    raise WorkflowError("stored skill type is not registered")
                if kind in EXECUTABLE_SKILL_TYPES:
                    clean = validate_steps(row.get("actions"))
                    if clean != row.get("actions"):
                        raise WorkflowError("stored steps changed; edit and review the exact draft again")
                elif row.get("actions") != [] or not row.get("instructions"):
                    raise WorkflowError("proposal-only skill must have instructions and no executable steps")
                derived = _capabilities_for_steps(row.get("actions", []))
                _validate_declared_capabilities(row.get("required_capabilities"), derived)
                row["approval_manifest"] = {
                    "digest": _manifest_digest(row), "reviewed_at": self._clock(),
                    "legacy_migrated": False,
                }
            else:
                row["approval_manifest"] = None
            executable = row.get("skill_type", "deterministic_local") in EXECUTABLE_SKILL_TYPES
            row["enabled"] = bool(approved and executable)
            row["state"] = ("enabled" if row["enabled"] else
                            "reviewed" if approved else "disabled")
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
                       if row.get("enabled")
                       and row.get("skill_type", "deterministic_local") in EXECUTABLE_SKILL_TYPES
                       and row.get("normalized_trigger") == norm]
            return copy.deepcopy(matches[0]) if len(matches) == 1 else None

    def run(self, workflow_id: str, dispatcher) -> dict:
        with self._lock:
            if workflow_id in self._running:
                raise WorkflowError("that workflow is already running")
            data = self._load()
            row = self._find(data, workflow_id)
            if row is None or not row.get("enabled"):
                raise WorkflowError("workflow is missing or has not been approved")
            if row.get("skill_type", "deterministic_local") not in EXECUTABLE_SKILL_TYPES:
                raise WorkflowError("this skill type has no executable adapter")
            clean_steps = validate_steps(row.get("actions"))
            if clean_steps != row.get("actions"):
                raise WorkflowError("stored steps changed; disable and review the workflow again")
            if row.get("required_capabilities") != _capabilities_for_steps(clean_steps):
                raise WorkflowError("stored capability requirements changed; disable and review again")
            approval = row.get("approval_manifest") or {}
            if approval.get("digest") != _manifest_digest(row):
                raise WorkflowError("reviewed skill manifest changed; disable and review it again")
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
