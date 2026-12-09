"""Consent-scoped, local Accessibility observation for Teach Mode.

This module records semantic event summaries in memory only. It never reads
text field values, window titles, screenshots, keyboard events, or pointer
coordinates. Nothing becomes a reusable skill until the owner reviews and
saves a typed draft through the existing WorkflowStore.
"""
from __future__ import annotations

import platform
import re
import threading
import time
from dataclasses import dataclass
from typing import Any, Callable


MAX_TARGETS = 4
MAX_SESSION_SECONDS = 600
MAX_EVENTS = 240
ALLOWED_NOTIFICATIONS = frozenset({
    "AXApplicationActivated", "AXFocusedWindowChanged", "AXMainWindowChanged",
    "AXFocusedUIElementChanged", "AXWindowCreated", "AXWindowMoved",
    "AXWindowResized", "AXMenuOpened", "AXMenuItemSelected",
})
SAFE_CONTROL_LABELS = frozenset({
    "open", "save", "save as", "cancel", "close", "done", "next", "back",
    "continue", "search", "find", "replace", "new", "edit", "view", "file",
    "window", "tools", "format", "settings", "preferences", "import", "export",
    "add", "remove", "delete", "clear", "copy", "cut", "paste", "select all", "print",
    "minimize", "maximize", "restore", "submit", "ok", "yes", "no",
})
_SENSITIVE_APP_MARKERS = (
    "browser", "chrome", "safari", "firefox", "edge", "mail", "outlook",
    "message", "chat", "slack", "teams", "zoom", "password", "keychain",
    "wallet", "bank", "finance", "citrix", "remote desktop", "vpn", "zoho",
    "sharepoint", "workdrive", "office", "terminal", "finder", "activity monitor",
    "auto update", "system settings", "windows app", "remote",
)
_PRIVATE_TEXT = re.compile(
    r"(?:[/\\]|@|https?://|\b\d{4,}\b|\b(?:account|balance|message|password|token)\b)",
    re.IGNORECASE,
)


class TeachModeError(ValueError):
    """A refused or unavailable Teach Mode operation."""


_SESSION: "TeachSession | None" = None
_SESSION_LOCK = threading.Lock()


@dataclass(frozen=True)
class TargetApplication:
    bundle_id: str
    name: str


def _safe_app(target: TargetApplication) -> TargetApplication:
    bundle_id = str(target.bundle_id or "").strip().lower()
    name = " ".join(str(target.name or "").split())[:80]
    identity = f"{bundle_id} {name}".casefold()
    if not bundle_id or len(bundle_id) > 200 or not name:
        raise TeachModeError("choose a running application with a valid name and bundle id")
    if any(marker in identity for marker in _SENSITIVE_APP_MARKERS):
        raise TeachModeError("Teach Mode is unavailable for browsers, communications, credentials, finance, or remote-access apps")
    if any(ord(char) < 32 for char in bundle_id + name):
        raise TeachModeError("application identity contains unsupported characters")
    return TargetApplication(bundle_id, name)


def _safe_control_label(label: Any) -> str:
    text = " ".join(str(label or "").split()).casefold()
    if text in SAFE_CONTROL_LABELS and not _PRIVATE_TEXT.search(text):
        return text
    return ""


def discover_teachable_apps() -> list[TargetApplication]:
    """List running, non-sensitive apps the owner can explicitly select."""
    if platform.system() != "Darwin":
        return []
    try:
        from AppKit import NSApplicationActivationPolicyRegular, NSWorkspace
        rows: dict[str, TargetApplication] = {}
        for app in NSWorkspace.sharedWorkspace().runningApplications():
            if app.activationPolicy() != NSApplicationActivationPolicyRegular:
                continue
            bundle_id = str(app.bundleIdentifier() or "").strip().lower()
            name = str(app.localizedName() or "").strip()
            if not bundle_id or bundle_id == "com.vijay.thozha3":
                continue
            try:
                target = _safe_app(TargetApplication(bundle_id, name))
            except TeachModeError:
                continue
            rows[bundle_id] = target
        # Keep the built-in disposable acceptance targets available in the
        # selector even when the user has not opened them yet.
        workspace = NSWorkspace.sharedWorkspace()
        for bundle_id, name in (("com.apple.calculator", "Calculator"),
                                ("com.apple.textedit", "TextEdit")):
            if bundle_id in rows:
                continue
            if workspace.URLForApplicationWithBundleIdentifier_(bundle_id):
                rows[bundle_id] = TargetApplication(bundle_id, name)
        return sorted(rows.values(), key=lambda item: item.name.casefold())
    except Exception:
        return []


class TeachSession:
    """One owner-authorized observation session, bounded in time and scope."""

    def __init__(self, *, clock: Callable[[], float] = time.monotonic,
                 observer_factory: Callable[["TeachSession", list[TargetApplication]], Any] | None = None):
        self._clock = clock
        self._observer_factory = observer_factory or MacAccessibilityObserver
        self._lock = threading.RLock()
        self._observer = None
        self._targets: dict[str, TargetApplication] = {}
        self._events: list[dict] = []
        self._started = 0.0
        self._expires = 0.0
        self._state = "stopped"
        self._stop_reason = ""

    @property
    def state(self) -> str:
        with self._lock:
            if self._state == "active" and self._clock() >= self._expires:
                self._state = "expired"
                self._stop_reason = "The authorized observation time expired."
                if self._observer is not None:
                    self._observer.stop()
            return self._state

    def start(self, targets: list[TargetApplication], *, owner_authorized: bool,
              duration_seconds: int = 300) -> None:
        if not owner_authorized:
            raise TeachModeError("start requires the owner to authorize the visible observation session")
        if platform.system() != "Darwin":
            raise TeachModeError("semantic Teach Mode observation is currently supported only on macOS")
        if not isinstance(targets, list) or not 1 <= len(targets) <= MAX_TARGETS:
            raise TeachModeError(f"select 1 to {MAX_TARGETS} applications for this session")
        safe_targets = [_safe_app(target) for target in targets]
        if len({target.bundle_id for target in safe_targets}) != len(safe_targets):
            raise TeachModeError("each selected application must be unique")
        try:
            seconds = int(duration_seconds)
        except (TypeError, ValueError):
            raise TeachModeError("session duration must be a whole number of seconds")
        if not 30 <= seconds <= MAX_SESSION_SECONDS:
            raise TeachModeError(f"session duration must be between 30 and {MAX_SESSION_SECONDS} seconds")
        with self._lock:
            if self._state == "active":
                raise TeachModeError("a Teach Mode session is already active")
            self._targets = {target.bundle_id: target for target in safe_targets}
            self._events = []
            self._started = self._clock()
            self._expires = self._started + seconds
            self._stop_reason = ""
            self._state = "active"
            observer = self._observer_factory(self, safe_targets)
            self._observer = observer
            try:
                observer.start()
            except Exception:
                self._state = "stopped"
                self._observer = None
                self._targets = {}
                raise TeachModeError("Accessibility observation could not start; no recording was retained")

    def record(self, notification: str, bundle_id: str, *, role: str = "",
               subrole: str = "", label: Any = "") -> bool:
        """Accept a redacted semantic event from the scoped OS observer."""
        with self._lock:
            if self._state != "active" or self._clock() >= self._expires:
                return False
            app = self._targets.get(str(bundle_id or "").lower())
            if app is None:
                self._stop_locked("Observation stopped after focus moved outside the selected applications.")
                return False
            if ("secure" in str(subrole).casefold() or "dialog" in str(subrole).casefold()
                    or str(role) in {"AXSecureTextField", "AXDialog", "AXSheet"}):
                self._stop_locked("Observation stopped at a secure field or dialog.")
                return False
            if notification not in ALLOWED_NOTIFICATIONS:
                return False
            safe_role = str(role or "")[:48]
            if safe_role in {"AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField"}:
                safe_role = "editable-control"
            event = {
                "at_ms": max(0, int((self._clock() - self._started) * 1000)),
                "event": notification,
                "app_id": app.bundle_id,
                "app_name": app.name,
                "role": safe_role,
                "control": _safe_control_label(label),
            }
            if self._events and self._events[-1] == event:
                return False
            if len(self._events) >= MAX_EVENTS:
                self._stop_locked("Observation stopped at the session event limit.")
                return False
            self._events.append(event)
            return True

    def stop(self, reason: str = "Stopped by the owner.") -> list[dict]:
        with self._lock:
            self._stop_locked(reason)
            return [dict(row) for row in self._events]

    def take_review_events(self) -> list[dict]:
        """Return the bounded proposal input and immediately discard raw events."""
        events = self.stop("Observation stopped for owner review.")
        with self._lock:
            self._events = []
            self._targets = {}
        return events

    def events_snapshot(self) -> list[dict]:
        """A short, redacted view for the visible Learning Center."""
        with self._lock:
            return [dict(row) for row in self._events]

    def status(self) -> dict:
        with self._lock:
            state = self.state
            remaining = max(0, int(self._expires - self._clock())) if state == "active" else 0
            return {"state": state, "remaining_seconds": remaining,
                    "selected_apps": [app.name for app in self._targets.values()],
                    "event_count": len(self._events), "stop_reason": self._stop_reason}

    def _stop_locked(self, reason: str) -> None:
        if self._state == "active":
            self._state = "stopped"
            self._stop_reason = str(reason)[:160]
        if self._observer is not None:
            self._observer.stop()
            self._observer = None


def create_observed_skill_draft(store: Any, events: list[dict], *,
                                name: str, trigger: str) -> dict:
    """Turn only observed app activations into a disabled typed draft.

    Focus and menu notifications remain review evidence; they are not guessed
    into action steps. The current executor can safely reopen explicitly
    selected applications, while the owner may add supported window actions in
    the review panel.
    """
    steps = proposed_observed_steps(events)
    if not steps:
        raise TeachModeError("no application changes were observed reliably; no skill draft was saved")
    return store.create_skill_draft(
        name, trigger, "native_desktop", steps,
        {"origin": "user_demonstration", "source": "local_accessibility_observation"},
    )


def proposed_observed_steps(events: list[dict]) -> list[dict]:
    unique: dict[str, str] = {}
    for event in events:
        if event.get("event") != "AXApplicationActivated":
            continue
        bundle_id = str(event.get("app_id") or "").lower()
        app_name = str(event.get("app_name") or "").strip()
        if not bundle_id or not app_name:
            continue
        target = _safe_app(TargetApplication(bundle_id, app_name))
        unique.setdefault(target.bundle_id, target.name)
    return [{"tool": "open_app", "parameters": {"app_name": app_name}}
            for app_name in unique.values()][:12]


def get_teach_session() -> TeachSession:
    global _SESSION
    with _SESSION_LOCK:
        if _SESSION is None:
            _SESSION = TeachSession()
        return _SESSION


class MacAccessibilityObserver:
    """Listen to notifications from selected app processes only; no input hooks."""

    def __init__(self, session: TeachSession, targets: list[TargetApplication]):
        self._session = session
        self._targets = {target.bundle_id: target for target in targets}
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._observers: list[tuple[Any, Any, Any, list[str]]] = []
        self._callbacks: list[Any] = []
        self._attached: set[int] = set()
        self._last_active = ""
        self._own_bundle_id = "com.vijay.thozha3"
        self._failure = ""

    def start(self) -> None:
        self._thread = threading.Thread(target=self._run, name="ThozhaTeachMode", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()

    @staticmethod
    def _frontmost() -> tuple[str, int, str]:
        try:
            from AppKit import NSWorkspace
            app = NSWorkspace.sharedWorkspace().frontmostApplication()
            if app is None:
                return "", 0, ""
            return (str(app.bundleIdentifier() or "").lower(),
                    int(app.processIdentifier()), str(app.localizedName() or ""))
        except Exception:
            return "", 0, ""

    @staticmethod
    def _running_target_pids(target_bundle_ids: set[str]) -> dict[int, str]:
        try:
            from AppKit import NSWorkspace
            rows = {}
            for app in NSWorkspace.sharedWorkspace().runningApplications():
                bundle = str(app.bundleIdentifier() or "").lower()
                if bundle in target_bundle_ids:
                    rows[int(app.processIdentifier())] = bundle
            return rows
        except Exception:
            return {}

    @staticmethod
    def _attribute(AS: Any, element: Any, key: str) -> Any:
        try:
            error, value = AS.AXUIElementCopyAttributeValue(element, key, None)
            return value if error == 0 else None
        except Exception:
            return None

    def _callback(self, AS: Any, bundle: str):
        def receive(_observer, element, notification, _context):
            try:
                front_bundle, _pid, _name = self._frontmost()
                if front_bundle != bundle:
                    return
                role = str(self._attribute(AS, element, "AXRole") or "")
                subrole = str(self._attribute(AS, element, "AXSubrole") or "")
                if ("secure" in subrole.casefold() or "dialog" in subrole.casefold()
                        or role in {"AXSecureTextField", "AXDialog", "AXSheet"}):
                    self._session.record(str(notification), bundle,
                                         role=role, subrole=subrole)
                    return
                # Never read AXValue, AXTitle of windows, selected text, or
                # editable-control content. A small fixed label set is enough
                # to build a reviewable semantic proposal without retaining
                # document names, user-entered text, or arbitrary screen text.
                label = ""
                if role in {"AXButton", "AXMenuItem", "AXCheckBox", "AXRadioButton",
                            "AXPopUpButton", "AXToolbarButton", "AXTab"}:
                    label = self._attribute(AS, element, "AXTitle") or ""
                self._session.record(str(notification), bundle, role=role, label=label)
            except Exception:
                # Observation errors must stop at the bounded session, never
                # escape into the target app or read arbitrary properties.
                self._session.stop("Observation stopped after an Accessibility error.")
        return receive

    def _attach(self, AS: Any, CF: Any, pid: int, bundle: str) -> None:
        if pid in self._attached:
            return
        callback = self._callback(AS, bundle)
        error, observer = AS.AXObserverCreate(pid, callback, None)
        if error or observer is None:
            return
        app_element = AS.AXUIElementCreateApplication(pid)
        added = []
        for notification_name in ALLOWED_NOTIFICATIONS:
            try:
                error = AS.AXObserverAddNotification(
                    observer, app_element, notification_name, None)
                if not error:
                    added.append(notification_name)
            except Exception:
                continue
        if not added:
            return
        source = AS.AXObserverGetRunLoopSource(observer)
        CF.CFRunLoopAddSource(CF.CFRunLoopGetCurrent(), source, CF.kCFRunLoopDefaultMode)
        self._observers.append((observer, source, app_element, added))
        self._callbacks.append(callback)
        self._attached.add(pid)

    def _run(self) -> None:
        try:
            import ApplicationServices as AS
            import CoreFoundation as CF
            if not AS.AXIsProcessTrusted():
                self._session.stop("macOS Accessibility permission is not available; observation did not start.")
                return
            while not self._stop.is_set() and self._session.state == "active":
                from core.desktop_session import require_desktop
                require_desktop(input_action=True)
                bundle, pid, name = self._frontmost()
                if not bundle or bundle == "com.apple.loginwindow":
                    self._session.stop("Observation stopped because the desktop session is locked or unavailable.")
                    break
                if bundle not in self._targets and bundle != self._own_bundle_id:
                    self._session.stop("Observation stopped after focus left the selected applications.")
                    break
                if bundle in self._targets and bundle != self._last_active:
                    self._session.record("AXApplicationActivated", bundle, role="application")
                    self._last_active = bundle
                for target_pid, target_bundle in self._running_target_pids(set(self._targets)).items():
                    self._attach(AS, CF, target_pid, target_bundle)
                CF.CFRunLoopRunInMode(CF.kCFRunLoopDefaultMode, 0.20, False)
        except Exception as exc:
            try:
                from core.desktop_session import DesktopUnavailable
            except Exception:
                DesktopUnavailable = RuntimeError
            if isinstance(exc, DesktopUnavailable):
                self._session.stop(
                    "Observation stopped because the desktop session locked, Secure Input became active, or the desktop was unavailable.")
            else:
                self._session.stop("Accessibility observation is unavailable on this system.")
        finally:
            try:
                import ApplicationServices as AS
                import CoreFoundation as CF
                for observer, source, app_element, notifications in self._observers:
                    for notification in notifications:
                        try:
                            AS.AXObserverRemoveNotification(observer, app_element, notification)
                        except Exception:
                            pass
                    try:
                        CF.CFRunLoopRemoveSource(
                            CF.CFRunLoopGetCurrent(), source, CF.kCFRunLoopDefaultMode)
                    except Exception:
                        pass
            except Exception:
                pass
            self._observers.clear()
            self._callbacks.clear()
