"""Fail-closed macOS desktop context probes; no permission prompts or input taps."""
from __future__ import annotations

from ctypes import CDLL, c_bool
from functools import lru_cache


class DesktopUnavailable(RuntimeError):
    pass


def require_desktop(*, input_action: bool = False) -> None:
    from core import inputlock
    if inputlock.held():
        raise DesktopUnavailable("The assistant is locked.")
    try:
        import Quartz
        session = Quartz.CGSessionCopyCurrentDictionary() or {}
        if (session.get("CGSSessionScreenIsLocked") or
                not session.get("kCGSSessionOnConsoleKey") or
                not (session.get("kCGSessionLoginDoneKey") or
                     session.get("kCGSSessionLoginDoneKey"))):
            raise DesktopUnavailable("The macOS session is locked or not available on the console.")
        if input_action and _secure_input_probe()():
            raise DesktopUnavailable("macOS Secure Input is active.")
    except DesktopUnavailable:
        raise
    except Exception:
        raise DesktopUnavailable("The macOS desktop context could not be verified.") from None


@lru_cache(maxsize=1)
def _secure_input_probe():
    library = CDLL("/System/Library/Frameworks/Carbon.framework/Carbon")
    probe = library.IsSecureEventInputEnabled
    probe.argtypes = []
    probe.restype = c_bool
    return probe


def hardware_activity(*, include_motion: bool = True) -> tuple[int, ...]:
    """Sample HID event counters, not content; no hooks and no event suppression."""
    import Quartz as q
    events = [q.kCGEventKeyDown, q.kCGEventFlagsChanged, q.kCGEventLeftMouseDown,
              q.kCGEventRightMouseDown, q.kCGEventOtherMouseDown, q.kCGEventScrollWheel]
    if include_motion:
        events.extend((q.kCGEventMouseMoved, q.kCGEventLeftMouseDragged,
                       q.kCGEventRightMouseDragged, q.kCGEventOtherMouseDragged))
    return tuple(q.CGEventSourceCounterForEventType(q.kCGEventSourceStateHIDSystemState, kind)
                 for kind in events)
