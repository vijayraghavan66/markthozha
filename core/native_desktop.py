"""Typed, local-only desktop capability. Call submit() from a worker thread.

Caller must construct requests from trusted user authorization, never directly
from model output. All input goes through Mark's screenact dispatcher.
"""
from __future__ import annotations

import hashlib
import io
import math
import re
import subprocess
import sys
import threading
import time
from contextlib import contextmanager
from dataclasses import dataclass, field
from enum import Enum
from typing import Callable, Literal

from core import calculator_ax, screenact, screenview
from core.calculator_ax import Product
from core.desktop_session import DesktopUnavailable, require_desktop

Rect = tuple[int, int, int, int]


class Status(str, Enum):
    VERIFIED = "verified"
    REFUSED = "refused"
    CANCELLED = "cancelled"
    DEADLINE = "deadline"
    UNVERIFIED = "unverified"
    UNSUPPORTED = "unsupported"
    BUSY = "busy"
    STALE = "stale"


@dataclass(frozen=True)
class AppRequest:
    operation: Literal["open", "switch", "quit"]
    bundle_id: str


@dataclass(frozen=True)
class WindowTarget:
    pid: int
    window_id: int


@dataclass(frozen=True)
class WindowRequest:
    target: WindowTarget
    operation: Literal["minimize", "restore", "move", "resize", "raise"]
    pair: tuple[int, int] | None = None


@dataclass(frozen=True)
class ObserveRequest:
    target: WindowTarget | None = None
    display: Rect | None = None
    region: Rect | None = None
    screenshot: bool = False


@dataclass(frozen=True)
class CalculatorRequest:
    pid: int
    product: Product


@dataclass(frozen=True)
class ElementRequest:
    target: WindowTarget
    element: screenview.Element = field(repr=False)
    expected_value: str = field(repr=False)
    text: str | None = field(default=None, repr=False)


@dataclass(frozen=True)
class Screenshot:
    bounds: Rect
    size: tuple[int, int]
    digest: str
    png: bytes = field(repr=False)

    @property
    def scales(self) -> tuple[float, float]:
        return self.size[0] / self.bounds[2], self.size[1] / self.bounds[3]

    def desktop_point(self, pixel: tuple[int, int]) -> tuple[int, int]:
        x, y = pixel
        w, h = self.size
        if not (type(x) is int and type(y) is int and 0 <= x < w and 0 <= y < h):
            raise ValueError("Pixel lies outside the authorized capture.")
        l, t, dw, dh = self.bounds
        return l + x * dw // w, t + y * dh // h


@dataclass(frozen=True)
class VisualClickRequest:
    """One user-approved click, not a goal or an executable model response."""
    target: WindowTarget
    before: Screenshot = field(repr=False)
    pixel: tuple[int, int]
    expected_after: str  # digest of exact expected pixels, for deterministic fixtures


@dataclass(frozen=True)
class VisualScrollRequest:
    """One bounded wheel action; verifies a caller-approved exact after frame."""
    target: WindowTarget
    before: Screenshot = field(repr=False)
    pixel: tuple[int, int]
    expected_after: str
    direction: Literal["up", "down", "left", "right"]
    amount: int


Request = (AppRequest | WindowRequest | ObserveRequest | CalculatorRequest | ElementRequest
           | VisualClickRequest | VisualScrollRequest)


@dataclass(frozen=True)
class Progress:
    phase: Literal["dispatched", "verified"]
    action: str
    elapsed_ms: float


@dataclass(frozen=True)
class Result:
    status: Status
    detail: str
    elapsed_ms: float
    dispatched: int = 0
    observation: screenview.View | None = field(default=None, repr=False)
    screenshot: Screenshot | None = field(default=None, repr=False)


class _Stop(RuntimeError):
    def __init__(self, status: Status, detail: str):
        super().__init__(detail)
        self.status = status


# The same reentrant lock covers one-shot legacy actions and whole Codex runs.
# Reentrancy is required because those runs dispatch verified individual actions
# through submit() while retaining ownership of the desktop.
_owner = threading.RLock()
_lease_state = threading.local()


def checkpoint() -> None:
    """Check the active full-task lease immediately before synthetic input."""
    check = getattr(_lease_state, "check", None)
    if callable(check):
        check()


@contextmanager
def owner_lease(*, cancel_event: threading.Event | None = None,
                timeout: float = 600.0, verify_context: bool = True,
                include_motion: bool = True):
    """Own desktop input for one bounded operation, including nested dispatches.

    The HID counters describe physical input only. Any change interrupts the
    owner before it can issue its next action. A lease is non-blocking so two
    automation tasks can never queue and unexpectedly take over later.

    ``include_motion=False`` is for pointer-free Accessibility work (AXPress,
    AXSelectedText): those never use the physical cursor, so merely moving the
    mouse must not cancel them. Human key presses, clicks and scrolls still do.
    """
    inherited = getattr(_lease_state, "check", None)
    if inherited is not None:
        if not _owner.acquire(blocking=False):
            raise DesktopUnavailable("Another desktop-control request is active.")
        try:
            inherited()
            yield inherited
            inherited()
        finally:
            _owner.release()
        return
    if not _owner.acquire(blocking=False):
        raise DesktopUnavailable("Another desktop-control request is active.")
    started = time.monotonic()
    cancelled = cancel_event if cancel_event is not None else threading.Event()
    counters = None
    try:
        if verify_context and sys.platform == "darwin":
            require_desktop(input_action=True)
            from core.desktop_session import hardware_activity
            counters = hardware_activity() if include_motion else hardware_activity(include_motion=False)

        def check():
            nonlocal counters
            if cancelled.is_set():
                raise _Stop(Status.CANCELLED, "The desktop request was cancelled.")
            if time.monotonic() - started >= timeout:
                raise _Stop(Status.DEADLINE, "The desktop request ran out of time.")
            if verify_context and sys.platform == "darwin":
                require_desktop(input_action=True)
                from core.desktop_session import hardware_activity
                current = hardware_activity() if include_motion else hardware_activity(include_motion=False)
                if counters is not None and current != counters:
                    raise _Stop(Status.CANCELLED,
                                "Human keyboard or pointer activity interrupted the request.")
                counters = current
            return max(0.0, timeout - (time.monotonic() - started))

        previous = getattr(_lease_state, "check", None)
        _lease_state.check = check
        try:
            yield check
        finally:
            if previous is None:
                try:
                    del _lease_state.check
                except AttributeError:
                    pass
            else:
                _lease_state.check = previous
        check()
    finally:
        _owner.release()


def capabilities() -> dict:
    if sys.platform != "darwin":
        return {"supported": False, "reason": "The typed native desktop interface currently requires macOS."}
    return {"supported": True, "operations": ("open", "switch", "quit", "minimize", "restore",
            "move", "resize", "raise", "observe", "calculator", "ax_press", "ax_type", "visual_click", "visual_scroll"),
            "perception": screenview.capabilities(), "external_transfers": False}


def _notify(callback, event):
    if callback is not None:
        try:
            callback(event)
        except Exception:
            pass  # A presentation callback is not part of action delivery.


def _application(target: WindowTarget) -> screenview.View:
    if target.pid <= 0 or target.window_id <= 0:
        raise ValueError("An explicit PID and window ID are required.")
    view = screenview.look_application(target.pid, budget_s=1.2)
    if view.degraded or view.window_id != target.window_id:
        raise _Stop(Status.STALE, "The selected window is no longer the target app's inspectable AX window.")
    return view


def _contains(outer: Rect, inner: Rect) -> bool:
    l, t, w, h = outer
    x, y, a, b = inner
    return a > 0 and b > 0 and l <= x and t <= y and x + a <= l + w and y + b <= t + h


def _bounds(rect: Rect) -> dict:
    return dict(zip(("left", "top", "width", "height"), rect, strict=True))


def _capture(req: ObserveRequest) -> Screenshot:
    if req.target is not None:
        if req.display is not None or req.region is not None:
            raise ValueError("Choose either a window or a display/region.")
        image, bounds, _ = screenview.capture_mac_window(req.target.pid, req.target.window_id)
    else:
        if req.display is None:
            raise ValueError("Choose a display explicitly for display or region capture.")
        displays = screenview.monitors()[1:]
        if _bounds(req.display) not in displays:
            raise _Stop(Status.STALE, "The selected display geometry changed.")
        rect = req.region or req.display
        if not _contains(req.display, rect):
            raise ValueError("The region must be contained in the selected display.")
        image, bounds, _ = screenview.capture(_bounds(rect))
    if image.width * image.height > 16_000_000:
        raise ValueError("The capture exceeds the pixel limit.")
    payload = io.BytesIO()
    image.save(payload, format="PNG", compress_level=2)
    png = payload.getvalue()
    if len(png) > 24_000_000:
        raise ValueError("The capture exceeds the byte limit.")
    rect = tuple(bounds[k] for k in ("left", "top", "width", "height"))
    digest = hashlib.sha256(image.tobytes()).hexdigest()
    return Screenshot(rect, image.size, digest, png)


def _app_action(req, check, sent, pause):
    from AppKit import NSRunningApplication, NSWorkspace
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{1,200}", req.bundle_id):
        raise ValueError("Use an installed application's exact bundle identifier.")
    def running():
        return [a for a in NSRunningApplication.runningApplicationsWithBundleIdentifier_(req.bundle_id)
                if not a.isTerminated()]
    instances = running()
    if len(instances) > 1:
        raise ValueError("Multiple instances match; no app action was sent.")
    if instances and screenview.is_own_pid(instances[0].processIdentifier()):
        raise ValueError("Desktop commands cannot target the assistant itself.")
    if req.operation == "open":
        workspace = NSWorkspace.sharedWorkspace()
        if workspace.URLForApplicationWithBundleIdentifier_(req.bundle_id) is None:
            raise ValueError("The requested application is not installed.")
        check()
        result = subprocess.run(["/usr/bin/open", "-b", req.bundle_id], capture_output=True,
                                timeout=check(), check=False)
        if result.returncode:
            raise ValueError("macOS refused to open the requested app.")
        predicate = lambda: len(running()) == 1
    elif req.operation in ("switch", "quit"):
        if len(instances) != 1:
            raise ValueError("The requested application is not running.")
        app = instances[0]
        if req.operation == "quit":
            # Normal termination only. Never force or answer a save dialog.
            check()
            if not app.terminate():
                raise ValueError("macOS refused the requested application action.")
            predicate = lambda: bool(app.isTerminated())
        else:
            pid = int(app.processIdentifier())
            predicate = lambda: screenview.foreground_pid() == pid
            if predicate():
                return f"Application {req.bundle_id} already has focus."
            # Launch Services can activate an existing app while the HUD is
            # in the background. NSRunningApplication activation is cooperative
            # on modern macOS and can refuse in that situation.
            url = app.bundleURL()
            path = str(url.path() or "") if url is not None else ""
            if not path.startswith("/") or not path.endswith(".app") or app.isTerminated():
                raise ValueError("The running application's bundle could not be resolved.")
            result = subprocess.run(["/usr/bin/open", "-a", path], capture_output=True,
                                    timeout=check(), check=False)
            if result.returncode:
                raise ValueError("macOS refused to activate the requested app.")
    else:
        raise ValueError("Unsupported application operation.")
    sent(req.operation)
    _verify(predicate, check, pause)
    return f"Application {req.operation} verified for {req.bundle_id}."


def _verify(predicate, check, pause):
    for _ in range(12):
        check()
        if predicate():
            return
        pause(0.1)
    raise _Stop(Status.UNVERIFIED, "The requested state could not be verified; no input was retried.")


def submit(request: Request, *, cancel_event: threading.Event | None = None,
           timeout: float = 20.0, action_budget: int = 12,
           progress: Callable[[Progress], None] | None = None,
           pointer: Callable[[dict], None] | None = None) -> Result:
    started = time.monotonic()
    elapsed = lambda: (time.monotonic() - started) * 1000
    if sys.platform != "darwin":
        return Result(Status.UNSUPPORTED, "The typed desktop capability requires macOS.", elapsed())
    if (not isinstance(timeout, (int, float)) or not math.isfinite(timeout) or not 0 < timeout <= 60
            or type(action_budget) is not int or not 0 <= action_budget <= 16):
        return Result(Status.REFUSED, "Invalid timeout or action budget.", elapsed())
    if not _owner.acquire(blocking=False):
        return Result(Status.BUSY, "Another native desktop request is active.", elapsed())
    cancelled = cancel_event if cancel_event is not None else threading.Event()
    count = 0
    view = None
    shot = None
    mutable = not isinstance(request, ObserveRequest)

    human_input = None
    physical = isinstance(request, (VisualClickRequest, VisualScrollRequest))
    include_motion = True

    def check():
        nonlocal human_input
        if cancelled.is_set():
            raise _Stop(Status.CANCELLED, "The desktop request was cancelled.")
        left = timeout - (time.monotonic() - started)
        if left <= 0:
            raise _Stop(Status.DEADLINE, "The desktop request ran out of time.")
        require_desktop(input_action=mutable)
        if mutable:
            from core.desktop_session import hardware_activity
            counters = hardware_activity()
            if human_input is not None and (counters != human_input if include_motion
                                             else counters[:6] != human_input[:6]):
                raise _Stop(Status.CANCELLED, "Human keyboard or pointer activity interrupted the request.")
            human_input = counters
        return left

    def pause(delay):
        cancelled.wait(min(delay, check()))

    def sent(action):
        nonlocal count
        count += 1
        _notify(progress, Progress("dispatched", action, elapsed()))

    succeeded = False
    try:
        check()
        if mutable and action_budget < 1:
            raise ValueError("The request exceeds its action budget.")
        if isinstance(request, ObserveRequest):
            if not request.screenshot and (request.target is None or request.display or request.region):
                raise ValueError("Choose a window for AX observation, or a display/region for capture.")
            # A screenshot-only request does not read AX or require Accessibility.
            if request.screenshot:
                shot = _capture(request)
            else:
                view = _application(request.target)
            detail = "Local desktop observation captured."
        elif isinstance(request, AppRequest):
            detail = _app_action(request, check, sent, pause)
        elif isinstance(request, WindowRequest):
            from core.native_window import execute
            detail = execute(request, check, sent, pause, _verify)
        elif isinstance(request, CalculatorRequest):
            from AppKit import NSRunningApplication
            product = request.product
            if any(not re.fullmatch(r"0|[1-9][0-9]{0,3}", term) for term in (product.left, product.right)):
                raise ValueError("Use two nonnegative Calculator operands of up to four digits each.")
            if len(product.left) + len(product.right) + 3 > action_budget:
                raise ValueError("The Calculator request may exceed its action budget.")
            app = NSRunningApplication.runningApplicationWithProcessIdentifier_(request.pid)
            if app is None or app.bundleIdentifier() != "com.apple.calculator":
                raise ValueError("The PID does not identify macOS Calculator.")
            verified = calculator_ax.execute(product, pid=request.pid,
                        observe=lambda: screenview.look_application(request.pid, "Calculator", budget_s=1.2),
                        check=check, pause=pause, observer=pointer, dispatched=lambda _: sent("ax_press"))
            detail = f"Calculator verified {product.left} × {product.right} = {verified}."
        elif isinstance(request, ElementRequest):
            if screenview.is_own_pid(request.target.pid):
                raise ValueError("Desktop commands cannot target the assistant itself.")
            view = _application(request.target)
            target = view.by_id(request.element.eid)
            if target != request.element or not target.interactable or target.protected:
                raise _Stop(Status.STALE, "The authorized Accessibility control changed.")
            if request.expected_value == target.value:
                raise ValueError("The requested postcondition already holds; no action was sent.")
            check()
            if request.text is None:
                act = screenact.accessibility_click(target, pid=view.pid, observer=pointer, allow_background=True)
            else:
                act = screenact.accessibility_type_text(request.text, pid=view.pid, target=target, observer=pointer)
            if not act.ok:
                raise _Stop(Status.UNVERIFIED, "The native action was not confirmed; no retry was attempted.")
            sent("ax_press" if request.text is None else "ax_type")
            def value_verified():
                nonlocal view
                view = _application(request.target)
                control = view.by_id(target.eid)
                return (control is not None and not control.protected and control.role == target.role
                        and control.rect == target.rect and control.identifier == target.identifier
                        and (control.name == target.name or bool(target.identifier))
                        and control.value == request.expected_value)
            _verify(value_verified, check, pause)
            detail = "The Accessibility value was independently verified."
        elif physical:
            scrolling = isinstance(request, VisualScrollRequest)
            if scrolling and (request.direction not in ("up", "down", "left", "right")
                              or type(request.amount) is not int or not 1 <= request.amount <= 20):
                raise ValueError("Supply a wheel direction and 1–20 notches.")
            if not re.fullmatch(r"[a-f0-9]{64}", request.expected_after) or request.expected_after == request.before.digest:
                raise ValueError("Supply a distinct expected screenshot digest.")
            if screenview.is_own_pid(request.target.pid):
                raise ValueError("Desktop commands cannot target the assistant itself.")
            scope = ObserveRequest(target=request.target, screenshot=True)
            shot = _capture(scope)
            if (shot.digest, shot.bounds, shot.size) != (request.before.digest, request.before.bounds, request.before.size):
                raise _Stop(Status.STALE, "The screen changed; select the target again from the fresh screenshot.")
            x, y = shot.desktop_point(request.pixel)
            def aim():
                check()
                if (screenview.foreground_pid() != request.target.pid
                        or screenview.window_pid_at(x, y) != request.target.pid
                        or screenview.mac_window_id_at(x, y) != request.target.window_id):
                    raise _Stop(Status.STALE, "The selected window no longer owns this point.")
            aim()
            # During our own pointer move, use non-motion HID counters plus the
            # dispatcher's exact cursor landing check. Keep the prior counters so
            # no new baseline can accidentally mask a user's click or keystroke.
            include_motion = False
            refusal = None

            def before_dispatch():
                nonlocal shot, refusal
                try:
                    check()
                    shot = _capture(scope)
                    if (shot.digest, shot.bounds, shot.size) != (
                            request.before.digest, request.before.bounds, request.before.size):
                        raise _Stop(Status.STALE, "The target window changed before the press.")
                    aim()
                except (_Stop, DesktopUnavailable) as exc:
                    refusal = exc
                    raise

            point = screenact.Point(x, y, "vision", "Selected scroll area" if scrolling else "Selected control")
            if scrolling:
                act = screenact.scroll(request.direction, request.amount, target=point,
                                       observer=pointer, before_wheel=before_dispatch)
            else:
                act = screenact.click(point, observer=pointer, before_press=before_dispatch)
            if refusal is not None:
                raise refusal
            if not act.ok:
                raise _Stop(Status.UNVERIFIED, "The pointer action could not be confirmed; no retry was attempted.")
            sent("visual_scroll" if scrolling else "visual_click")
            human_input = None  # start a new post-dispatch HID baseline
            include_motion = True
            def pixels_verified():
                nonlocal shot
                shot = _capture(scope)
                return (shot.digest == request.expected_after and shot.bounds == request.before.bounds
                        and shot.size == request.before.size)
            _verify(pixels_verified, check, pause)
            detail = "The pointer action's expected screenshot was verified."
        else:
            raise ValueError("Unsupported native desktop request.")
        check()
        _notify(progress, Progress("verified", "result", elapsed()))
        succeeded = True
        return Result(Status.VERIFIED, detail, elapsed(), count, view, shot)
    except _Stop as exc:
        status, detail = exc.status, str(exc)
    except (DesktopUnavailable, calculator_ax.CalculatorError, ValueError, PermissionError) as exc:
        status, detail = Status.UNVERIFIED if count else Status.REFUSED, str(exc)
    except subprocess.TimeoutExpired:
        status, detail = Status.DEADLINE, "The launch command timed out; check the actual app state before retrying."
    except Exception as exc:
        status, detail = Status.UNVERIFIED, f"The desktop request could not be verified ({type(exc).__name__})."
    finally:
        if not succeeded or cancelled.is_set():
            _notify(pointer, {"phase": "clear"})
        _owner.release()
    return Result(status, detail, elapsed(), count, view, shot)
