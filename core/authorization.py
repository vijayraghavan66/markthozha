"""Risk-based assistant permissions; separate from OS privacy and desktop leases.

Persistent grants are narrow capabilities chosen by the owner. Temporary grants
live only in this process and expire. Neither can override macOS TCC, the native
desktop owner, Codex workspace sandboxing, or an action-specific high-risk gate.
"""
from __future__ import annotations

import secrets
import threading
import time
from pathlib import Path
from typing import Any

MODES = ("ask_every_time", "trusted", "custom", "full_access")
# Full access: every classified capability in every app/workspace, plus screen
# sharing with Gemini/Codex, runs without a prompt. Still gated: sensitive
# actions (sending messages), shutdown/restart/close-with-unsaved-work, and the
# camera. macOS TCC and the Codex sandbox are unaffected.
CAPABILITIES = {
    "application_launch": "Open applications",
    "window_switch": "Switch application windows",
    "calculator_ax": "Calculator AX operations",
    "native_accessibility": "Harmless Accessibility actions",
    "app_scroll": "Scroll inside approved applications",
    "public_web_research": "Public web research",
    "public_repo_research": "Public repository research",
    "background_subagents": "Spawn bounded background agents",
    "workspace_edit": "Edit approved personal workspaces",
    "build_verify": "Run supported builds and verification",
    "memory_write": "Save owner-requested memory",
    "monitor_management": "Add or remove user-requested monitors",
    "undo": "Undo a recent reversible assistant action",
    "reversible_settings": "Change reversible settings such as volume, brightness, or appearance",
    "external_communication": "Send a message or communication",
    "semantic_navigation": "Find, point to and explain controls in any app (no setting changes)",
}
TRUSTED_DEFAULT_CAPABILITIES = frozenset({
    "application_launch", "window_switch", "calculator_ax",
    "native_accessibility", "app_scroll", "public_web_research",
    "public_repo_research", "background_subagents", "workspace_edit",
    "build_verify", "memory_write", "monitor_management", "undo", "reversible_settings",
    "semantic_navigation",
})
APP_SCOPED = frozenset({"window_switch", "calculator_ax", "native_accessibility", "app_scroll"})
WORKSPACE_SCOPED = frozenset({"workspace_edit", "build_verify"})
SESSION_CAPABILITIES = frozenset({"screen_share"})
SCREEN_SHARE_SCOPES = frozenset({
    ("codex_cli", "computer_use"),
    ("gemini_live", "screen_process"),
    ("gemini_live", "screen_find"),
    ("gemini_live", "screen_click"),
})
MAX_SESSION_SECONDS = 3600
MAX_DECISIONS = 50
_LOCK = threading.RLock()
_SESSION_GRANTS: list[dict] = []


class AuthorizationError(ValueError):
    pass


def _normal_app(value: Any) -> str:
    name = " ".join(str(value or "").split())
    if not name or len(name) > 120 or any(ord(c) < 32 for c in name):
        raise AuthorizationError("application name is empty or invalid")
    return name.casefold()


def normalize_workspace(value: Any, *, must_exist: bool = True) -> str:
    """A selected personal directory under home, not a file or broad root."""
    raw = str(value or "").strip()
    if not raw:
        raise AuthorizationError("choose a workspace folder")
    path = Path(raw).expanduser()
    try:
        resolved = path.resolve(strict=must_exist)
        home = Path.home().resolve()
    except OSError:
        raise AuthorizationError("workspace path could not be resolved") from None
    if must_exist and not resolved.is_dir():
        raise AuthorizationError("workspace must be an existing folder")
    if resolved == home or home not in resolved.parents:
        raise AuthorizationError("workspace must be a specific personal folder under your home directory")
    return str(resolved)


def _workspace_matches(path: Any, roots: list[str]) -> bool:
    if not path:
        return False
    try:
        target = Path(str(path)).expanduser().resolve(strict=False)
        for root in roots:
            approved = Path(root).expanduser().resolve(strict=False)
            if target == approved or approved in target.parents:
                return True
    except OSError:
        return False
    return False


def _defaults() -> dict:
    return {
        "mode": "trusted",
        "trusted_capabilities": sorted(TRUSTED_DEFAULT_CAPABILITIES),
        "custom_capabilities": [],
        "trusted_apps": ["Calculator", "TextEdit", "Spotify"],
        "custom_apps": [],
        "trusted_workspaces": [str(Path.home() / "Desktop" / "JarvisProjects")],
        "custom_workspaces": [],
    }


def get_settings() -> dict:
    from memory.config_manager import load_api_keys
    stored = load_api_keys().get("authorization_policy")
    defaults = _defaults()
    if not isinstance(stored, dict):
        return defaults
    mode = stored.get("mode")
    result = dict(defaults)
    if mode in MODES:
        result["mode"] = mode
    for field in ("trusted_capabilities", "custom_capabilities"):
        value = stored.get(field)
        if isinstance(value, list):
            result[field] = sorted({str(item) for item in value if item in CAPABILITIES})
    for field in ("trusted_apps", "custom_apps"):
        value = stored.get(field)
        if isinstance(value, list):
            clean = []
            for item in value[:100]:
                try:
                    name = _normal_app(item)
                    clean.append(" ".join(str(item).split()))
                except AuthorizationError:
                    continue
            result[field] = list(dict.fromkeys(clean))
    for field in ("trusted_workspaces", "custom_workspaces"):
        value = stored.get(field)
        if isinstance(value, list):
            clean = []
            for item in value[:50]:
                try:
                    clean.append(normalize_workspace(item, must_exist=False))
                except AuthorizationError:
                    continue
            result[field] = list(dict.fromkeys(clean))
    return result


def save_settings(settings: dict) -> dict:
    if not isinstance(settings, dict):
        raise AuthorizationError("permission settings must be an object")
    mode = str(settings.get("mode") or "").strip().lower()
    if mode not in MODES:
        raise AuthorizationError("choose Ask every time, Trusted assistant, Custom, or Full access")
    clean = _defaults()
    clean["mode"] = mode
    for field in ("trusted_capabilities", "custom_capabilities"):
        values = settings.get(field, [])
        if not isinstance(values, list) or set(values) - set(CAPABILITIES):
            raise AuthorizationError(f"{field} contains an unknown capability")
        clean[field] = sorted(set(values))
    for field in ("trusted_apps", "custom_apps"):
        values = settings.get(field, [])
        if not isinstance(values, list) or len(values) > 100:
            raise AuthorizationError(f"{field} must be a list of at most 100 apps")
        clean[field] = list(dict.fromkeys(
            " ".join(_normal_app(item).split()) for item in values))
    for field in ("trusted_workspaces", "custom_workspaces"):
        values = settings.get(field, [])
        if not isinstance(values, list) or len(values) > 50:
            raise AuthorizationError(f"{field} must be a list of at most 50 folders")
        clean[field] = list(dict.fromkeys(
            normalize_workspace(item, must_exist=False) for item in values))
    from memory.config_manager import update_config
    update_config(authorization_policy=clean)
    return clean


def _clean_scope(scope: dict | None) -> dict:
    if scope is None:
        return {}
    if not isinstance(scope, dict) or set(scope) - {"app", "workspace", "provider", "purpose"}:
        raise AuthorizationError("authorization scope has an unsupported field")
    clean = {}
    if scope.get("app"):
        clean["app"] = _normal_app(scope["app"])
    if scope.get("workspace"):
        clean["workspace"] = normalize_workspace(scope["workspace"], must_exist=False)
    if scope.get("provider"):
        clean["provider"] = str(scope["provider"]).strip().lower()
    if scope.get("purpose"):
        clean["purpose"] = str(scope["purpose"]).strip().lower()
    return clean


def grant_session(capability: str, scope: dict, ttl_seconds: int = 900) -> dict:
    cap = str(capability or "").strip().lower()
    if cap not in SESSION_CAPABILITIES:
        raise AuthorizationError("this capability cannot receive a session-scoped grant")
    clean_scope = _clean_scope(scope)
    if cap == "screen_share":
        pair = (clean_scope.get("provider"), clean_scope.get("purpose"))
        if pair not in SCREEN_SHARE_SCOPES:
            raise AuthorizationError("choose an exact screen-sharing provider and purpose")
        if pair == ("gemini_live", "screen_process") and clean_scope.get("app") == "camera":
            raise AuthorizationError("camera sharing requires its own per-use confirmation")
    try:
        seconds = int(ttl_seconds)
    except (TypeError, ValueError):
        raise AuthorizationError("session duration must be a whole number of seconds") from None
    if not 60 <= seconds <= MAX_SESSION_SECONDS:
        raise AuthorizationError(f"session duration must be 60 to {MAX_SESSION_SECONDS} seconds")
    grant = {"id": "sg_" + secrets.token_hex(6), "capability": cap,
             "scope": clean_scope, "created": time.time(),
             "expires": time.monotonic() + seconds, "ttl_seconds": seconds}
    with _LOCK:
        _prune_grants_locked()
        _SESSION_GRANTS.append(grant)
    record_decision(cap, clean_scope, "session_grant", title="Session permission granted")
    return dict(grant)


def _prune_grants_locked() -> None:
    now = time.monotonic()
    _SESSION_GRANTS[:] = [row for row in _SESSION_GRANTS if row["expires"] > now]


def active_session_grants() -> list[dict]:
    with _LOCK:
        _prune_grants_locked()
        out = []
        for row in _SESSION_GRANTS:
            out.append({**row, "remaining_seconds": max(0, int(row["expires"] - time.monotonic()))})
        return out


def revoke_session_grant(grant_id: str) -> bool:
    removed = None
    with _LOCK:
        for row in list(_SESSION_GRANTS):
            if row["id"] == str(grant_id):
                removed = row
                _SESSION_GRANTS.remove(row)
                break
    if removed is not None:
        record_decision(removed["capability"], removed["scope"], "revoked",
                        title="Temporary permission revoked")
    return removed is not None


def revoke_all_session_grants() -> int:
    with _LOCK:
        count = len(_SESSION_GRANTS)
        removed = list(_SESSION_GRANTS)
        _SESSION_GRANTS.clear()
    for row in removed:
        record_decision(row["capability"], row["scope"], "revoked",
                        title="Temporary permission revoked")
    return count


def has_session_grant(capability: str, scope: dict | None = None) -> bool:
    cap = str(capability or "").strip().lower()
    clean_scope = _clean_scope(scope)
    settings = get_settings()
    if settings["mode"] == "ask_every_time":
        return False
    if settings["mode"] == "full_access" and cap == "screen_share":
        # Owner chose full access: screen and camera sharing run without a
        # prompt; record_decision posts a visible "shared with ..." notice.
        return True
    with _LOCK:
        _prune_grants_locked()
        return any(row["capability"] == cap and row["scope"] == clean_scope
                   for row in _SESSION_GRANTS)


def screen_share_scope(action: str, parameters: dict | None = None) -> dict:
    p = parameters or {}
    route = str(action or "").strip().lower()
    provider, purpose = {
        "computer_use": ("codex_cli", "computer_use"),
        "openai_computer_use": ("openai_api", "openai_computer_use"),
        "screen_find": ("gemini_live", "screen_find"),
        "screen_click": ("gemini_live", "screen_click"),
        "screen_process": ("gemini_live", "screen_process"),
        "screen_debug": ("gemini_live", "screen_debug"),
    }.get(route, ("", ""))
    app = p.get("target_app") or p.get("app_name") or p.get("app")
    if not app and route == "screen_process":
        angle = str(p.get("angle") or "screen").strip().lower()
        app = "camera" if angle == "camera" else "screen"
    if not app:
        app = "screen"
    return _clean_scope({"provider": provider, "purpose": purpose, "app": app})


def is_allowed(capability: str, scope: dict | None = None, *, sensitive: bool = False) -> bool:
    cap = str(capability or "").strip().lower()
    clean_scope = _clean_scope(scope)
    settings = get_settings()
    if settings["mode"] == "ask_every_time":
        return False
    if has_session_grant(cap, clean_scope):
        return True
    if settings["mode"] == "full_access":
        # Everything the owner asks for runs, sensitive actions included.
        return cap in CAPABILITIES
    if sensitive:
        return False
    if settings["mode"] == "trusted":
        if cap not in settings["trusted_capabilities"]:
            return False
        return _scope_allowed(cap, clean_scope, settings["trusted_apps"],
                              settings["trusted_workspaces"], mode="trusted")
    if settings["mode"] == "custom" and cap in settings["custom_capabilities"]:
        return _scope_allowed(cap, clean_scope, settings["custom_apps"],
                              settings["custom_workspaces"], mode="custom")
    return False


def _scope_allowed(capability: str, scope: dict, apps: list[str],
                   workspaces: list[str], *, mode: str) -> bool:
    if capability == "application_launch":
        if mode == "trusted":
            return True
        app = scope.get("app")
        return bool(app) and any(_normal_app(item) == app for item in apps)
    if capability in APP_SCOPED:
        app = scope.get("app")
        if not app:
            return False
        return any(_normal_app(item) == app for item in apps)
    if capability in WORKSPACE_SCOPED:
        return _workspace_matches(scope.get("workspace"), workspaces)
    return True


def frontmost_app_name() -> str:
    """Read the foreground application name without touching desktop input."""
    try:
        from AppKit import NSWorkspace
        app = NSWorkspace.sharedWorkspace().frontmostApplication()
        return str(app.localizedName() or "") if app is not None else ""
    except Exception:
        return ""


def action_requirement(name: str, parameters: dict | None = None) -> dict | None:
    """Classify a bounded action before dispatch; specialized gates remain in charge."""
    p = dict(parameters or {})
    tool = str(name or "").strip().lower()
    if tool == "open_app":
        return {"capability": "application_launch", "scope": {}, "sensitive": False,
                "title": "Open application", "detail": f"Open {str(p.get('app_name') or 'the requested application')[:120]}."}
    if tool == "web_search":
        return {"capability": "public_web_research", "scope": {}, "sensitive": False,
                "title": "Search the public web", "detail": "Run the requested public web search."}
    if tool == "repo_research":
        return {"capability": "public_repo_research", "scope": {}, "sensitive": False,
                "title": "Research public repository", "detail": "Read the requested public GitHub repository through its public API."}
    if tool == "background_tasks" and str(p.get("action") or "list").lower() == "start":
        return {"capability": "background_subagents", "scope": {}, "sensitive": False,
                "title": "Start background task", "detail": "Start a bounded background task from the user's request."}
    if tool == "manage_monitor" and str(p.get("action") or "").lower() in {"add", "remove"}:
        topic = " ".join(str(p.get("topic") or "").split())[:120]
        return {"capability": "monitor_management", "scope": {},
                "title": "Update a user-requested monitor",
                "detail": f"{str(p.get('action')).lower().title()} the monitor for {topic or 'the selected topic'}.",
                "sensitive": False}
    if tool == "save_memory":
        category = str(p.get("category") or "notes")[:40]
        key = str(p.get("key") or "")[:80]
        return {"capability": "memory_write", "scope": {},
                "title": "Save an owner memory entry",
                "detail": f"Save the {category}/{key} entry in Thozha's editable local memory.",
                "sensitive": False}
    if tool == "undo" and str(p.get("action") or "undo").lower() != "list":
        return {"capability": "undo", "scope": {}, "sensitive": False,
                "title": "Undo recent assistant action",
                "detail": "Reverse the most recent supported change made by Thozha.",
                "sensitive": False}
    if tool == "dev_agent":
        mode = str(p.get("mode") or ("improve" if p.get("folder") else "build")).lower()
        if mode in {"build", "improve", "resume"}:
            if mode == "build":
                workspace = str(Path.home() / "Desktop" / "JarvisProjects")
            else:
                workspace = p.get("folder") or str(Path.home() / "Desktop" / "JarvisProjects")
            return {"capability": "workspace_edit", "scope": {"workspace": workspace},
                    "sensitive": False, "title": "Edit personal project workspace",
                    "detail": f"Let the coding agent write within {workspace}. The project sandbox and verifier remain enforced."}
    if tool == "computer_settings":
        action = str(p.get("action") or "").lower()
        if action in {"restart", "shutdown", "toggle_wifi", "lock_screen",
                      "sleep_display", "screen_off"}:
            return None  # irreversible/disruptive actions keep their own explicit gate
        reversible = {"volume_up", "volume_down", "volume_set", "set_volume",
                      "mute", "unmute", "toggle_mute", "brightness_up",
                      "brightness_down", "brightness_set", "set_brightness",
                      "dark_mode", "media_play_pause", "media_next", "next_track",
                      "media_previous", "previous_track", "media_stop", "pause_video",
                      "play_pause"}
        if action in reversible:
            return {"capability": "reversible_settings", "scope": {},
                    "title": "Change reversible setting",
                    "detail": f"Apply the requested reversible computer setting: {action}.",
                    "sensitive": False}
        desktop_input = {"type_text", "press_key", "write_on_screen", "type", "write",
                         "click", "double_click", "right_click", "scroll_up", "scroll_down",
                         "page_up", "page_down", "next_tab", "prev_tab", "go_back",
                         "go_forward", "zoom_in", "zoom_out", "zoom_reset", "find_on_page",
                         "focus_search", "new_tab", "close_tab", "save", "paste", "cut",
                         "undo", "redo", "select_all", "enter", "escape"}
        if action in desktop_input:
            app = p.get("app") or frontmost_app_name()
            return {"capability": "native_accessibility", "scope": ({"app": app} if app else {}),
                    "title": "Control application",
                    "detail": f"Run the requested computer action in {app or 'the foreground app'}.",
                    "sensitive": False}
    if tool == "window_control":
        action = str(p.get("action") or "").lower()
        if action in {"list", "volume", "close_others"}:
            return None  # read-only, reversible sound, or existing bulk-close confirmation
        app = p.get("app") or frontmost_app_name()
        return {"capability": "window_switch", "scope": ({"app": app} if app else {}),
                "sensitive": False, "title": "Manage application window",
                "detail": f"Run the requested reversible window action in {app or 'the foreground app'}."}
    if tool == "computer_control":
        action = str(p.get("action") or "").lower()
        if action in {"computer_use", "openai_computer_use", "screen_find", "screen_click"}:
            # These paths have their own per-task screenshot transfer gate.
            # Local Calculator multiplication is a separate typed capability.
            if action in {"computer_use", "openai_computer_use"}:
                goal = str(p.get("text") or p.get("description") or "")
                try:
                    from core.calculator_ax import parse_calculator_task, parse_product
                    explicit_target = str(p.get("target_app") or p.get("app_name") or "").casefold()
                    resolved_target = explicit_target or frontmost_app_name().casefold()
                    if resolved_target == "calculator" and parse_product(goal):
                        return {"capability": "calculator_ax", "scope": {"app": "Calculator"},
                                "sensitive": False, "title": "Operate Calculator locally",
                                "detail": "Use Calculator's verified local Accessibility controls; no screenshot transfer."}
                    if not explicit_target and parse_calculator_task(goal):
                        return {"capability": "calculator_ax", "scope": {"app": "Calculator"},
                                "sensitive": False, "title": "Operate Calculator locally",
                                "detail": "Use Calculator's verified local Accessibility controls; no screenshot transfer."}
                except Exception:
                    pass
            return None
        if action in {"close_app", "close_application", "quit_app"}:
            return None  # preserve app-specific close/unsaved-work gate
        if action in {"scroll"}:
            app = p.get("target_app") or frontmost_app_name()
            return {"capability": "app_scroll", "scope": ({"app": app} if app else {}),
                    "sensitive": False, "title": "Scroll in application",
                    "detail": f"Scroll within {app or 'the foreground app'} using native control."}
        if action in {"type", "smart_type", "click", "left_click", "double_click",
                      "right_click", "hotkey", "press", "move", "drag", "paste",
                      "clear_field", "focus_window"}:
            app = p.get("target_app") or p.get("app_name") or frontmost_app_name()
            return {"capability": "native_accessibility", "scope": ({"app": app} if app else {}),
                    "sensitive": False, "title": "Control application",
                    "detail": f"Run the requested native action in {app or 'the foreground app'}."}
    if tool == "desktop_agent":
        intent = str(p.get("intent") or "do").lower()
        app = p.get("app") or frontmost_app_name()
        if intent in {"find", "point", "highlight", "explain"}:
            # Local observation plus non-consequential navigation only; the
            # agent's validator refuses value changes and consequential labels.
            return {"capability": "semantic_navigation", "scope": {}, "sensitive": False,
                    "title": "Show a control",
                    "detail": f"Navigate {app or 'the current app'} and point to the requested control without changing it."}
        return {"capability": "native_accessibility", "scope": ({"app": app} if app else {}),
                "sensitive": False, "title": "Operate application",
                "detail": f"Use Accessibility controls in {app or 'the current app'} for the requested task."}
    if tool == "send_message":
        recipient = str(p.get("receiver") or "the selected recipient")[:120]
        platform_name = str(p.get("platform") or "messaging app")[:80]
        body = str(p.get("message_text") or "")[:500]
        return {"capability": "external_communication", "scope": {"app": platform_name},
                "sensitive": True, "title": f"Send message to {recipient}",
                "detail": f"Platform: {platform_name}. Recipient: {recipient}.\nMessage:\n{body}"}
    return None


def authorization_required(requirement: dict) -> bool:
    return not is_allowed(requirement["capability"], requirement.get("scope"),
                          sensitive=bool(requirement.get("sensitive")))


_SHARE_NOTICE_CB = None
_SHARE_PROVIDERS = {"gemini_live": "Gemini", "codex_cli": "Codex (OpenAI)",
                    "openai_api": "OpenAI"}


def bind_share_notice(callback) -> None:
    """main.py binds a (message) -> None callback that shows the owner a notice."""
    global _SHARE_NOTICE_CB
    _SHARE_NOTICE_CB = callback


def full_access_enabled() -> bool:
    try:
        return get_settings()["mode"] == "full_access"
    except Exception:
        return False


def notify_share(message: str) -> None:
    cb = _SHARE_NOTICE_CB
    if cb is None:
        return
    try:
        cb(str(message)[:200])
    except Exception:
        pass


def record_decision(capability: str, scope: dict | None, decision: str, *, title: str = "") -> None:
    """Keep a bounded, local audit row without task text or tool arguments."""
    row = {"at": time.time(), "capability": str(capability)[:64],
           "scope": _clean_scope(scope), "decision": str(decision)[:32],
           "title": " ".join(str(title or "").split())[:100]}
    if row["capability"] == "screen_share" and row["decision"] in {
            "session_grant_used", "approved", "automatically_allowed"}:
        provider = _SHARE_PROVIDERS.get(row["scope"].get("provider"), "the AI provider")
        what = "camera frame" if row["scope"].get("app") == "camera" else "screen image"
        notify_share(f"Shared a {what} with {provider}")
    try:
        from memory.config_manager import load_api_keys, update_config
        config = load_api_keys()
        history = config.get("authorization_decisions", [])
        history = history if isinstance(history, list) else []
        update_config(authorization_decisions=(history + [row])[-MAX_DECISIONS:])
    except Exception:
        pass


def recent_decisions() -> list[dict]:
    try:
        from memory.config_manager import load_api_keys
        value = load_api_keys().get("authorization_decisions", [])
        return [dict(row) for row in value[-MAX_DECISIONS:] if isinstance(row, dict)] \
            if isinstance(value, list) else []
    except Exception:
        return []

