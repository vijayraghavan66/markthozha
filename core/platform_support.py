"""
core/platform_support.py — what this particular machine can actually let the
assistant do, and what it cannot.

WHY THIS EXISTS
    "It doesn't work properly on Linux" and "it's bad on macOS" were reported
    for a long time without anybody being able to say WHICH part failed. The
    answer turns out to be the same in both cases, and it is not a bug in any
    one file: on some systems the operating system refuses to let any program
    drive the keyboard, the mouse or the screen, and everything built on top of
    that then fails silently.

    LINUX / WAYLAND
        Wayland is the default session on Ubuntu 22.04 and later, on Fedora,
        and on current GNOME and KDE. It has no equivalent of X11's "any client
        may synthesise input anywhere" — that was the security hole it was
        designed to close. So `pyautogui` cannot type or click, `mss` cannot
        capture the screen, and `xdotool` and `wmctrl` do nothing. None of them
        raises: they return success and have no effect, which is the worst
        possible failure and precisely why this reads as "the assistant is
        broken" rather than "the platform does not permit this".

    macOS / PERMISSIONS
        Driving the keyboard needs Accessibility, and capturing the screen
        needs Screen Recording. Both are off until the user grants them in
        System Settings, and until then the same APIs return success and do
        nothing.

WHAT THIS MODULE DOES ABOUT IT
    It does not fix any of that — none of it is fixable from inside the app.
    It makes it VISIBLE: the limits are reported to the user in the activity
    log, and, more importantly, to the MODEL through `_describe_limits`, so the
    assistant says "I can't drive the screen in this session, because Wayland
    does not allow it" instead of cheerfully reporting a click that never
    happened.

    That is the same rule the rest of this release follows: never claim an
    outcome that was not observed. A platform that forbids the action is just
    another thing that was not observed.
"""
from __future__ import annotations

import os
import platform
import shutil
import sys
from dataclasses import dataclass, field


@dataclass
class Support:
    """What is possible here. Every field is a fact about THIS machine."""

    os_name: str
    can_control_input: bool = True      # type, click, hotkeys
    can_capture_screen: bool = True     # screenshots, vision
    can_capture_microphone: bool = True # speech input
    can_focus_windows: bool = True      # raise another app's window
    notes: list[str] = field(default_factory=list)

    @property
    def fully_capable(self) -> bool:
        return (self.can_control_input and self.can_capture_screen
                and self.can_focus_windows)


def macos_permissions() -> dict[str, bool | None]:
    """Read the current process' macOS TCC permissions without prompting.

    ``True`` and ``False`` are authoritative results from Apple's preflight
    APIs. ``None`` means that the API could not be loaded or called, so the
    permission is unknown. This function never calls a request/prompt API.
    """
    result: dict[str, bool | None] = {
        "accessibility": None,
        "screen_recording": None,
        "microphone": None,
    }
    if platform.system() != "Darwin":
        return result

    try:
        import ApplicationServices as AS
        check = getattr(AS, "AXIsProcessTrusted", None)
        if callable(check):
            result["accessibility"] = bool(check())
    except Exception:
        pass

    try:
        import Quartz
        check = getattr(Quartz, "CGPreflightScreenCaptureAccess", None)
        if callable(check):
            result["screen_recording"] = bool(check())
    except Exception:
        pass

    try:
        import AVFoundation as AV
        check = getattr(AV.AVCaptureDevice, "authorizationStatusForMediaType_", None)
        media = getattr(AV, "AVMediaTypeAudio", "soun")
        if callable(check):
            status = check(media)
            authorized = getattr(AV, "AVAuthorizationStatusAuthorized", 3)
            denied = getattr(AV, "AVAuthorizationStatusDenied", 2)
            restricted = getattr(AV, "AVAuthorizationStatusRestricted", 1)
            if status == authorized:
                result["microphone"] = True
            elif status in (denied, restricted):
                result["microphone"] = False
            else:
                result["microphone"] = None
    except Exception:
        pass
    return result


def request_missing_macos_permissions() -> list[str]:
    """Ask macOS to show its native grant UI for currently denied capabilities.

    This only requests that macOS present its own permission flow. It never
    toggles a setting, edits the TCC database, or grants access on the user's
    behalf. Call once from the app's startup path, after showing health status.
    """
    if platform.system() != "Darwin":
        return []
    requested: list[str] = []
    state = macos_permissions()
    if state.get("accessibility") is False:
        try:
            import ApplicationServices as AS
            prompt = getattr(AS, "AXIsProcessTrustedWithOptions", None)
            option = getattr(AS, "kAXTrustedCheckOptionPrompt", None)
            if callable(prompt) and option is not None:
                prompt({option: True})
                requested.append("Accessibility")
        except Exception:
            pass
    if state.get("screen_recording") is False:
        try:
            import Quartz
            request = getattr(Quartz, "CGRequestScreenCaptureAccess", None)
            if callable(request):
                request()
                requested.append("Screen Recording")
        except Exception:
            pass
    return requested


def _linux_session() -> str:
    """'wayland', 'x11', or '' when there is no graphical session at all."""
    session = (os.environ.get("XDG_SESSION_TYPE") or "").strip().lower()
    if session in ("wayland", "x11"):
        return session
    # XDG_SESSION_TYPE is not always set — a compositor's own variable is the
    # reliable second opinion, and DISPLAY is the last one.
    if os.environ.get("WAYLAND_DISPLAY"):
        return "wayland"
    if os.environ.get("DISPLAY"):
        return "x11"
    return ""


def detect() -> Support:
    """Work out what this machine permits. Never raises, never blocks.

    Deliberately cheap — environment variables and `shutil.which` — because it
    runs at startup and because the expensive way to find out is to try the
    action and watch it silently do nothing, which is the problem.
    """
    system = platform.system()

    if system == "Windows":
        return Support(os_name="Windows")

    if system == "Darwin":
        support = Support(os_name="macOS")
        permissions = macos_permissions()
        if permissions["accessibility"] is False:
            support.can_control_input = False
            support.notes.append(
                "macOS Accessibility permission is not available for native control. "
                "This does not block opening applications. To click or type in another app, "
                "enable Thozha 4.0 in System Settings > Privacy & Security > Accessibility, "
                "then restart it."
            )
        elif permissions["accessibility"] is None:
            support.can_control_input = False
            support.notes.append(
                "macOS Accessibility permission could not be checked because "
                "the native preflight API is unavailable; native input is unavailable "
                "until permission can be verified. Application launching remains available."
            )

        if permissions["screen_recording"] is False:
            support.can_capture_screen = False
            support.notes.append(
                "macOS Screen Recording permission is denied for this app. "
                "Enable it in System Settings > Privacy & Security > Screen "
                "Recording, then restart the app."
            )
        elif permissions["screen_recording"] is None:
            support.can_capture_screen = False
            support.notes.append(
                "macOS Screen Recording permission could not be checked "
                "because the native preflight API is unavailable; capture is "
                "unavailable until permission can be verified."
            )
        if permissions["microphone"] is False:
            support.can_capture_microphone = False
            support.notes.append(
                "macOS Microphone permission is denied or restricted for "
                "Thozha 4.0. "
                "Enable it in System Settings > Privacy & Security > Microphone, "
                "then restart the app."
            )
        elif permissions["microphone"] is None:
            support.notes.append(
                "macOS Microphone permission could not be verified or has not "
                "been decided. Thozha will check whether the live input stream "
                "can open before labeling the microphone active."
            )
        return support

    # ── Linux ────────────────────────────────────────────────────────────────
    session = _linux_session()
    support = Support(os_name="Linux")

    if not session:
        support.can_control_input = False
        support.can_capture_screen = False
        support.can_focus_windows = False
        support.notes.append(
            "No graphical session was found, so nothing on this machine can be "
            "typed, clicked, captured or focused. Voice, memory, files and the "
            "web still work."
        )
        return support

    if session == "wayland":
        # The whole point of Wayland is that one client cannot drive another.
        # XWayland covers apps that ask for X11, but synthetic input into
        # native Wayland windows is not available to us at all.
        support.can_control_input = False
        support.can_capture_screen = False
        support.can_focus_windows = False
        support.notes.append(
            "This is a Wayland session, which does not let one program type, "
            "click, capture the screen or raise another program's window — by "
            "design, not by fault. Opening applications, files, the web, "
            "memory and the whole voice pipeline are unaffected. Logging out "
            "and choosing an Xorg session at the login screen restores the "
            "rest."
        )
        return support

    # X11: everything is possible, but two small tools carry window focus.
    if not (shutil.which("xdotool") or shutil.which("wmctrl")):
        support.can_focus_windows = False
        support.notes.append(
            "Neither xdotool nor wmctrl is installed, so an application that "
            "is already running cannot be brought to the front — it will be "
            "launched again instead. Install either one to fix that."
        )
    return support


def describe_for_model(support: Support) -> list[str]:
    """The limits, phrased for `_describe_limits` in main.py.

    Written as facts about the machine rather than as refusals, because a model
    told "you cannot do X here, and this is why" explains it to the user; a
    model told "do not do X" invents a reason.
    """
    lines: list[str] = []
    if not support.can_control_input:
        lines.append(
            "- Native control of other apps (typing, clicking, pressing keys, or "
            "Accessibility actions) is unavailable in this session. Opening an app "
            "through the app launcher remains available and does not require Accessibility. "
            "Do not say an app cannot be opened because native control is unavailable.")
    if not support.can_capture_screen:
        lines.append(
            "- You CANNOT see the screen in this session, for the same reason. "
            "Say so rather than describing anything.")
    if not support.can_capture_microphone:
        lines.append(
            "- You CANNOT hear microphone speech in this session because macOS "
            "has denied microphone access. Text input and typed requests still work.")
    if not support.can_focus_windows and support.can_control_input:
        lines.append(
            "- You cannot bring an already-running application to the front "
            "here; opening it starts another window instead.")
    return lines


def describe_for_user(support: Support) -> list[str]:
    """One line per note, for the activity log at startup."""
    return [f"SYS: {note}" for note in support.notes]


def _is_socket(path: str) -> bool:
    try:
        import stat
        return stat.S_ISSOCK(os.stat(path).st_mode)
    except OSError:
        return False


def choose_qt_audio_backend() -> str:
    """On Linux, point Qt Multimedia at the sound server this session really
    runs, before Qt picks one. Returns the backend set, "" when Qt's own
    choice is kept.

    Qt takes PipeWire whenever the PipeWire LIBRARY is installed — and many
    systems carry the library without running a PipeWire server (PulseAudio
    only, WSL, minimal desktops). There, Qt's PipeWire backend crashes the
    whole process (a segfault, nothing to catch) as soon as it lists the audio
    devices. So: a PipeWire server's socket is there → Qt's own choice; else a
    PulseAudio server → "pulseaudio"; else → "alsa". A QT_AUDIO_BACKEND the
    user set is never overridden.
    """
    if not sys.platform.startswith("linux") or os.environ.get("QT_AUDIO_BACKEND"):
        return ""
    run = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    remote = os.environ.get("PIPEWIRE_REMOTE") or "pipewire-0"
    if _is_socket(remote if os.path.isabs(remote) else os.path.join(run, remote)):
        return ""
    pulse = (os.environ.get("PULSE_SERVER") or "").strip()
    if pulse or _is_socket(os.path.join(run, "pulse", "native")):
        backend = "pulseaudio"
    else:
        backend = "alsa"
    os.environ["QT_AUDIO_BACKEND"] = backend
    return backend
