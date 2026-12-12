#computer_control.py
import io
import json
import platform
import re
import string
import subprocess
import sys
import threading
from contextlib import contextmanager

if platform.system() == "Windows":
    _WIN_HIDE: dict = {"creationflags": subprocess.CREATE_NO_WINDOW}
else:
    _WIN_HIDE: dict = {}
import time
import random
from pathlib import Path

from core import appidentity, outcome
from core.lazyimport import LazyModule, installed

# pyautogui and pyperclip are imported on first USE, not at launch — see
# core/lazyimport.py for why and for what stays the same. The flags still mean
# "is it installed?" and still answer without importing anything.
_PYAUTOGUI = installed("pyautogui")
_PYPERCLIP = installed("pyperclip")


def _configure_pyautogui(module) -> None:
    """Settings that used to sit beside the import, run once when it happens."""
    module.FAILSAFE = True
    module.PAUSE    = 0.05


pyautogui = LazyModule("pyautogui", _configure_pyautogui)
pyperclip = LazyModule("pyperclip")

def _base_dir() -> Path:
    if getattr(sys, "frozen", False):
        return Path(sys.executable).parent
    return Path(__file__).resolve().parent.parent


_BASE         = _base_dir()
_CONFIG_PATH  = _BASE / "config" / "api_keys.json"
_MEMORY_PATH  = _BASE / "memory" / "long_term.json"


@contextmanager
def _user_interrupt_event(player):
    """Bridge Mark's existing ESC/interrupt callback to a cancellable computer loop."""
    event = threading.Event()
    original = getattr(player, "on_interrupt", None) if player is not None else None
    wrapper = None
    if callable(original):
        def wrapper():
            event.set()
            return original()
        try:
            player.on_interrupt = wrapper
        except Exception:
            wrapper = None
    try:
        yield event
    finally:
        if wrapper is not None:
            try:
                if getattr(player, "on_interrupt", None) is wrapper:
                    player.on_interrupt = original
            except Exception:
                pass

def _load_config() -> dict:
    try:
        return json.loads(_CONFIG_PATH.read_text(encoding="utf-8"))
    except Exception:
        return {}

def _platform_os() -> str:
    return {"Windows": "windows", "Darwin": "mac", "Linux": "linux"}.get(
        platform.system(), "linux"
    )

def _get_os() -> str:
    return _load_config().get("os_system", _platform_os()).lower()


def _get_api_key() -> str:
    return _load_config().get("gemini_api_key", "")

_SAFE_SCREENSHOT_ROOTS = (
    Path.home(),
)

def _safe_screenshot_path(requested: str | None) -> Path:
    from core import temp_capture
    if not requested:
        # Assistant-owned: registered for deletion after use.
        return temp_capture.new_path()
    fallback = None
    try:
        p = Path(requested).expanduser().resolve()
        for root in _SAFE_SCREENSHOT_ROOTS:
            if p.is_relative_to(root.resolve()):
                p.parent.mkdir(parents=True, exist_ok=True)
                return p
    except Exception:
        pass
    from core import temp_capture
    return fallback or temp_capture.new_path()

def _require_pyautogui():
    """Refuse early, with the sentence that says what to install.

    The import itself is the module `__getattr__`'s job; this stays exactly
    what it was — the check that turns a missing optional dependency into an
    instruction rather than a traceback.
    """
    if not _PYAUTOGUI:
        raise RuntimeError("PyAutoGUI not installed. Run: pip install pyautogui")


def _require_pyperclip() -> bool:
    """Is the clipboard usable? Returns a bool rather than raising, because
    every caller already has a hotkey fallback written for the case where it
    is not — turning that into an exception would break the path built to
    survive it."""
    return _PYPERCLIP

_FIRST_NAMES = [
    "Alex", "Jordan", "Taylor", "Morgan", "Casey", "Riley", "Drew", "Quinn",
    "Avery", "Blake", "Cameron", "Dakota", "Emerson", "Finley", "Harper",
]
_LAST_NAMES = [
    "Smith", "Johnson", "Williams", "Brown", "Jones", "Garcia", "Miller",
    "Davis", "Wilson", "Moore", "Taylor", "Anderson", "Thomas", "Jackson",
]
_DOMAINS = ["gmail.com", "yahoo.com", "outlook.com", "proton.me", "mail.com"]


def _random_data(data_type: str) -> str:
    dt = data_type.lower().strip()

    if dt == "first_name":
        return random.choice(_FIRST_NAMES)

    if dt == "last_name":
        return random.choice(_LAST_NAMES)

    if dt == "name":
        return f"{random.choice(_FIRST_NAMES)} {random.choice(_LAST_NAMES)}"

    if dt == "email":
        first = random.choice(_FIRST_NAMES).lower()
        last  = random.choice(_LAST_NAMES).lower()
        num   = random.randint(10, 999)
        return f"{first}.{last}{num}@{random.choice(_DOMAINS)}"

    if dt == "username":
        return f"{random.choice(_FIRST_NAMES).lower()}{random.randint(100, 9999)}"

    if dt == "password":
        chars = string.ascii_letters + string.digits + "!@#$%"
        raw   = (
            random.choice(string.ascii_uppercase)
            + random.choice(string.digits)
            + random.choice("!@#$%")
            + "".join(random.choices(chars, k=9))
        )
        return "".join(random.sample(raw, len(raw)))

    if dt == "phone":
        return f"+1{random.randint(200,999)}{random.randint(1_000_000, 9_999_999)}"

    if dt == "birthday":
        y = random.randint(1980, 2000)
        m = random.randint(1, 12)
        d = random.randint(1, 28)
        return f"{m:02d}/{d:02d}/{y}"

    if dt == "address":
        num    = random.randint(100, 9999)
        street = random.choice(["Main St", "Oak Ave", "Park Blvd", "Elm St", "Cedar Ln"])
        return f"{num} {street}"

    if dt == "zip_code":
        return str(random.randint(10000, 99999))

    if dt == "city":
        return random.choice(["New York", "Los Angeles", "Chicago", "Houston", "Phoenix"])

    return f"random_{data_type}_{random.randint(1000, 9999)}"

def _user_profile() -> dict:
    """Read identity fields from long-term memory."""
    try:
        if _MEMORY_PATH.exists():
            data     = json.loads(_MEMORY_PATH.read_text(encoding="utf-8"))
            identity = data.get("identity", {})
            return {k: v.get("value", "") for k, v in identity.items()}
    except Exception:
        pass
    return {}


def _keyboard_fallback_enabled() -> bool:
    """Whether legacy computer-control actions may synthesize key input."""
    try:
        from memory.config_manager import get_keyboard_fallback_enabled
        return get_keyboard_fallback_enabled()
    except Exception:
        return False

def _type(text: str, interval: float = 0.03, player=None) -> str:
    value = str(text)
    if _get_os() == "mac":
        # Prefer the focused control's native AXSelectedText operation. It is
        # local to the frontmost app, refuses secure/unfocused controls, and
        # does not require keyboard fallback or screenshot sharing.
        try:
            from core import screenact, screenview
            view = screenview.look(budget_s=0.9, allow_ocr=False)
            if view.pid and view.source == "ax" and not view.degraded:
                act = screenact.accessibility_type_text(
                    value, pid=view.pid, observer=_pointer_observer(player))
                if act.ok:
                    return f"Typed {len(value)} characters through native Accessibility."
                if not _keyboard_fallback_enabled():
                    return f"Typing refused: {act.error}"
            elif not _keyboard_fallback_enabled():
                reason = "the frontmost app did not expose an Accessibility tree"
                if view.reason:
                    reason = str(view.reason).strip()[:240]
                return f"Typing refused: {reason}; no text was entered."
        except Exception as exc:
            if not _keyboard_fallback_enabled():
                return f"Typing refused: native Accessibility failed ({type(exc).__name__}); no text was entered."
    if not _keyboard_fallback_enabled():
        return "Typing refused: no safe focused Accessibility text field was available; no text was entered."
    from core import screenact
    act = screenact.type_text(value)
    return f"Typed {len(value)} characters." if act.ok else f"Typing refused: {act.error}"


def _type_into_named_app(text: str, app_name: str, player=None) -> str:
    """Type into one explicitly named app through its own focused AX control."""
    value = str(text or "")
    name = " ".join(str(app_name or "").split())
    if not value or not name:
        return outcome.failed("native_type", "text and a target app are required")
    if _get_os() != "mac":
        return _type(value, player=player)
    dispatch = getattr(player, "run_tool", None) if player is not None else None
    if not callable(dispatch):
        return outcome.failed("native_type", "the application dispatcher is unavailable",
                              app=name)
    opened = dispatch("open_app", {"app_name": name})
    if outcome.is_problem(opened):
        return opened
    pid = _wait_for_explicit_target_foreground(name)
    if not pid:
        return outcome.failed("native_type", f"{name} did not expose an inspectable window",
                              app=name)
    try:
        from core import screenact, screenview
        before = screenview.look_application(pid, name, budget_s=0.9, allow_ocr=False)
        if before.source != "ax" or before.degraded or before.pid != pid:
            return outcome.failed("native_type", "the target Accessibility view is unavailable",
                                  app=name)
        focused_edit = any(
            element.focused and element.role in {"edit", "textbox", "text"}
            and not element.protected for element in before.elements
        )
        if not focused_edit:
            return outcome.failed("native_type", "the target app has no safe focused text field",
                                  app=name)
        act = screenact.accessibility_type_text(
            value, pid=pid, observer=_pointer_observer(player))
        if not act.ok:
            return outcome.failed("native_type", act.error or "Accessibility rejected the text",
                                  app=name)
        after = screenview.look_application(pid, name, budget_s=0.9, allow_ocr=False)
        visible = "\n".join(str(element.value or "") for element in after.elements
                            if element.role in {"edit", "textbox", "text"}
                            and not element.protected)
        if after.source == "ax" and not after.degraded and value in visible:
            return outcome.done("native_type", app=name, characters=len(value), verified=True)
        return outcome.unverified(
            "native_type", "AX text insertion was dispatched, but the updated text was not exposed for verification",
            app=name, characters=len(value))
    except Exception as exc:
        return outcome.failed("native_type", f"Accessibility typing stopped ({type(exc).__name__})",
                              app=name)


def _smart_type(text: str, clear_first: bool = True) -> str:
    if not _keyboard_fallback_enabled():
        return "Typing refused: keyboard injection is off; enable Keyboard Fallback in Controls."
    from core import screenact
    if clear_first:
        cleared = screenact.press("command+a" if _get_os() == "mac" else "ctrl+a")
        if not cleared.ok:
            return f"Smart typing refused: {cleared.error}"
        deleted = screenact.press("delete")
        if not deleted.ok:
            return f"Smart typing refused: {deleted.error}"

    if len(text) > 20 and _require_pyperclip():
        pyperclip.copy(text)
        paste_key = "command" if _get_os() == "mac" else "ctrl"
        pasted = screenact.press(f"{paste_key}+v")
        if not pasted.ok:
            return f"Smart typing refused: {pasted.error}"
        return f"Smart-typed {len(str(text))} characters using the clipboard."

    act = screenact.type_text(str(text))
    return f"Smart-typed {len(str(text))} characters." if act.ok else f"Smart typing refused: {act.error}"


def _pointer_observer(player):
    """A passive UI callback. screenact emits only when real input is sent."""
    callback = getattr(player, "show_pointer_event", None) if player is not None else None
    return callback if callable(callback) else None


def _act_result(act) -> str:
    if not getattr(act, "ok", False):
        return f"{getattr(act, 'action', 'pointer action')} failed: {getattr(act, 'error', '')}"
    if getattr(act, "action", "") == "scroll" and not getattr(act, "target", ""):
        return "Scroll input was dispatched; the application result is not verified yet."
    x, y = getattr(act, "point", (0, 0))
    return (f"{getattr(act, 'action', 'Pointer action')} input was dispatched at "
            f"({x}, {y}); the application result is not verified yet.")


def _click(x=None, y=None, button: str = "left", clicks: int = 1,
           player=None) -> str:
    from core import screenact
    from core.screenact import Point
    if x is None or y is None:
        try:
            _require_pyautogui()
            x, y = pyautogui.position()
        except Exception as exc:
            return f"Click refused: could not read the current pointer ({type(exc).__name__})."
    try:
        point = Point(int(x), int(y), origin="vision", label="computer-control point")
    except (TypeError, ValueError):
        return "Click refused: screen coordinates must be integers."
    return _act_result(screenact.click(point, button=button, clicks=clicks,
                                       observer=_pointer_observer(player)))


def _hotkey(*keys) -> str:
    if not _keyboard_fallback_enabled():
        return "Hotkey refused: keyboard injection is off; enable Keyboard Fallback in Controls."
    from core import screenact
    act = screenact.press("+".join(str(k) for k in keys))
    if not act.ok:
        return f"Hotkey refused: {act.error}"
    return f"Hotkey: {'+'.join(keys)}"


def _press(key: str) -> str:
    if not _keyboard_fallback_enabled():
        return "Key press refused: keyboard injection is off; enable Keyboard Fallback in Controls."
    from core import screenact
    act = screenact.press(str(key))
    if not act.ok:
        return f"Key press refused: {act.error}"
    return f"Pressed: {key}"


def _scroll(direction: str = "down", amount: int = 3, player=None) -> str:
    from core import screenact
    try:
        amount = max(1, min(20, abs(int(amount))))
    except (TypeError, ValueError):
        return "Scroll refused: amount must be a whole number."
    return _act_result(screenact.scroll(
        direction=direction, amount=amount, observer=_pointer_observer(player)))


def _move(x: int, y: int, duration: float = 0.3, player=None) -> str:
    from core import screenact
    from core.screenact import Point
    try:
        point = Point(int(x), int(y), origin="vision", label="computer-control point")
    except (TypeError, ValueError):
        return "Move refused: screen coordinates must be integers."
    return _act_result(screenact.hover(point, observer=_pointer_observer(player)))


def _drag(x1: int, y1: int, x2: int, y2: int,
          duration: float = 0.5, player=None) -> str:
    from core import screenact
    from core.screenact import Point
    try:
        start = Point(int(x1), int(y1), origin="vision", label="drag start")
        end = Point(int(x2), int(y2), origin="vision", label="drag destination")
    except (TypeError, ValueError):
        return "Drag refused: screen coordinates must be integers."
    return _act_result(screenact.drag(start, end, duration=duration,
                                      observer=_pointer_observer(player)))


def _clipboard_get() -> str:
    if _require_pyperclip():
        return pyperclip.paste()
    if not _keyboard_fallback_enabled():
        return "Clipboard copy refused: keyboard injection is off and clipboard access is unavailable."
    _hotkey("ctrl", "c")
    time.sleep(0.2)
    return "(copied — pyperclip unavailable for read)"


def _clipboard_paste(text: str) -> str:
    if not _keyboard_fallback_enabled():
        return "Paste refused: keyboard injection is off; enable Keyboard Fallback in Controls."
    if _require_pyperclip():
        pyperclip.copy(text)
        time.sleep(0.1)
        paste_key = "command" if _get_os() == "mac" else "ctrl"
        from core import screenact
        act = screenact.press(f"{paste_key}+v")
        if not act.ok:
            return f"Paste refused: {act.error}"
        return f"Pasted {len(str(text))} characters."
    return "pyperclip not available"


def _screenshot(save_path: str | None = None) -> str:
    _require_pyautogui()
    path = _safe_screenshot_path(save_path)
    try:
        img  = pyautogui.screenshot()
        img.save(str(path))
    except Exception:
        from core import temp_capture
        temp_capture.release(path)
        raise
    if not save_path:
        from core import temp_capture
        # Nobody asked for a file: the image was only for a look. Keep it
        # just long enough for a caller in this turn, then delete it.
        threading.Timer(120.0, temp_capture.release, args=(path,)).start()
        return f"Screenshot captured (temporary, auto-deleted after use): {path}"
    return f"Screenshot saved: {path}"


def _clear_field() -> str:
    if not _keyboard_fallback_enabled():
        return "Clear refused: keyboard injection is off; enable Keyboard Fallback in Controls."
    select_key = "command" if _get_os() == "mac" else "ctrl"
    from core import screenact
    selected = screenact.press(f"{select_key}+a")
    if not selected.ok:
        return f"Field clear refused: {selected.error}"
    deleted = screenact.press("delete")
    if not deleted.ok:
        return f"Field clear refused: {deleted.error}"
    return "Field cleared"

def _focus_window(title: str) -> str:
    os_name = _get_os()

    if os_name == "windows":
        try:
            script = f'(New-Object -ComObject WScript.Shell).AppActivate("{title}")'
            subprocess.run(
                ["powershell", "-NoProfile", "-NonInteractive", "-Command", script],
                capture_output=True, timeout=5, **_WIN_HIDE,
            )
            time.sleep(0.3)
            return f"Focused window: {title}"
        except Exception as e:
            return f"focus_window (Windows) failed ({type(e).__name__}); details redacted"

    if os_name == "mac":
        script = (
            f'tell application "System Events" to '
            f'set frontmost of (first process whose name contains "{title}") to true'
        )
        try:
            subprocess.run(
                ["osascript", "-e", script],
                capture_output=True, timeout=5,
            )
            time.sleep(0.3)
            return f"Focused window: {title}"
        except Exception as e:
            return f"focus_window (macOS) failed ({type(e).__name__}); details redacted"

    if os_name == "linux":
        try:
            result = subprocess.run(
                ["wmctrl", "-a", title],
                capture_output=True, timeout=5,
            )
            if result.returncode == 0:
                time.sleep(0.3)
                return f"Focused window: {title}"
        except FileNotFoundError:
            pass
        try:
            result = subprocess.run(
                ["xdotool", "search", "--name", title, "windowactivate"],
                capture_output=True, timeout=5,
            )
            time.sleep(0.3)
            return f"Focused window: {title}"
        except FileNotFoundError:
            return "focus_window (Linux) requires wmctrl or xdotool"
        except Exception as e:
            return f"focus_window (Linux) failed ({type(e).__name__}); details redacted"

    return f"focus_window: unknown OS '{os_name}'"

def _close_app(app_name: str, confirmed_index: int | None = None) -> str:
    """Close the application the user named — that one, and never this one.

    THE BUG THIS REPLACES
        `computer_settings.close_app` was two lines:

            if _OS == "Darwin": pyautogui.hotkey("command", "q")
            else:               pyautogui.hotkey("alt", "f4")

        No target. It sent Alt+F4 to whatever window had focus, and while
        somebody is talking to the assistant the window with focus is very
        often the assistant — which is why people reported that asking it to
        close an app closed Thozha itself. It also returned nothing at all, so
        the model announced a success it had no information about.

        The keystroke is not fixable by aiming it better. "The focused window"
        is the wrong idea: the user named an application, so the application is
        what should be found and asked to close.

    HOW THIS ONE BEHAVES
        * The name is matched against what is actually RUNNING — no list of
          applications, so anything on any machine in any country works.
        * The assistant's own process tree is never a candidate. When the only
          thing matching is the assistant, that is said out loud rather than
          obeyed.
        * Two equally good matches is a question, not a coin toss. Closing the
          wrong window loses somebody's unsaved work.
        * It asks politely — WM_CLOSE on Windows, SIGTERM elsewhere — so an
          application with unsaved changes gets to say so, and it NEVER
          escalates to a kill.
        * It then checks whether the process is gone, and answers `done` only
          if it is.
    """
    app_name = (app_name or "").strip()
    if not app_name:
        return outcome.failed("close_app", "no application name was given")

    if not appidentity._PSUTIL:
        return outcome.failed(
            "close_app",
            "psutil is not installed, so running applications cannot be found "
            "- run: pip install psutil",
            app=app_name,
        )

    matches = appidentity.running(app_name)

    if not matches:
        # Nothing, or nothing that is not us. Telling those two apart matters:
        # "it is not running" and "the only thing by that name is me" need
        # completely different sentences.
        including_self = appidentity.running(app_name, include_self=True)
        if any(m.is_self for m in including_self):
            return outcome.failed(
                "close_app",
                "the only thing matching that name is the assistant itself, "
                "and it will not close itself - if the user really wants the "
                "assistant closed they should close its window themselves",
                app=app_name,
            )
        return outcome.failed(
            "close_app",
            "no running application matches that name - it may already be "
            "closed, or be running under a different name",
            app=app_name,
        )

    # Group by process NAME, because twenty `opera.exe` are one application
    # with nineteen helpers, not twenty applications — and closing "Opera"
    # means all of them. `matches` is already best-first, so insertion order
    # here ranks the groups.
    by_name: dict[str, list] = {}
    for match in matches:
        by_name.setdefault(match.label, []).append(match)

    ranked = list(by_name.items())          # [(name, [matches...]), ...]
    target_name, group = ranked[0]

    # Two DIFFERENT applications that answer equally well is a question, not a
    # coin toss. Only when they tie: "discord" beating "discordcanary" on an
    # exact match is a clear winner and interrupting the user to confirm it
    # would be the assistant refusing to do an unambiguous thing.
    if len(ranked) > 1 and not confirmed_index:
        best_score = group[0].score
        tied = [name for name, ms in ranked if ms[0].score == best_score]
        if len(tied) > 1:
            return outcome.ask(
                "close_app",
                f"more than one application matches '{app_name}' equally well: "
                f"{', '.join(tied[:4])} - which one should be closed?",
                app=app_name, candidates=len(tied),
            )
        print(f"[ComputerControl] close_app: '{app_name}' -> {target_name} "
              f"(also matched: {', '.join(n for n, _ in ranked[1:5])})")

    closed, still_open, reason = 0, 0, ""
    for match in group:
        gone, detail = appidentity.request_close(match)
        if gone:
            closed += 1
        else:
            still_open += 1
            reason = reason or detail

    if closed and not still_open:
        return outcome.done(
            "close_app", app=app_name, closed=target_name,
            processes=closed, verified=True,
        )

    if closed and still_open:
        # Partly gone. Common and benign for multi-process applications: the
        # window is shut and a background helper is taking its time. Said as
        # `unverified` because that is exactly what it is.
        return outcome.unverified(
            "close_app",
            f"{closed} of {closed + still_open} processes closed; the rest are "
            f"still running - {reason}",
            app=app_name, closed=target_name,
        )

    return outcome.failed(
        "close_app", reason or "the application did not close",
        app=app_name, matched=target_name,
    )


def _screen_find(description: str) -> tuple[int, int] | None:
    api_key = _get_api_key()
    if not api_key:
        print("[ComputerControl] ⚠️ No API key for screen_find")
        return None

    try:
        from google import genai
        from google.genai import types as gtypes

        _require_pyautogui()
        w, h  = pyautogui.size()
        img   = pyautogui.screenshot()
        # Retina: the screenshot is in pixels, clicks are in points. Work in
        # points so the model's answer is directly clickable.
        if img.size != (w, h):
            img = img.resize((w, h))
        # Paint the assistant's own windows out: the model must never see (or
        # pick) Thozha's island, workspace or overlays as a target.
        try:
            from PIL import ImageDraw
            from core import screenview
            d = ImageDraw.Draw(img)
            for (rx, ry, rw, rh) in screenview.own_window_rects():
                d.rectangle([rx, ry, rx + rw, ry + rh], fill=(0, 0, 0))
        except Exception:
            pass
        buf   = io.BytesIO()
        img.save(buf, format="PNG")
        image_bytes = buf.getvalue()

        prompt = (
            f"This is a screenshot of a {w}×{h} pixel screen. "
            f"Locate the UI element described as: '{description}'. "
            f"Reply with ONLY the center coordinates as: x,y "
            f"If the element is not visible, reply: NOT_FOUND"
        )

        from core import gemini
        response = gemini.call(
            [gtypes.Part.from_bytes(data=image_bytes, mime_type="image/png"), prompt],
            tier=gemini.FAST, timeout_ms=20_000,
        )
        if response is None:
            return None

        text = (response.text or "").strip()
        if "NOT_FOUND" in text.upper():
            return None

        match = re.search(r"(\d+)\s*,\s*(\d+)", text)
        if match:
            return int(match.group(1)), int(match.group(2))

    except Exception as e:
        print(f"[ComputerControl] ⚠️ screen_find failed ({type(e).__name__}); details redacted.")

    return None

def _wait_for_explicit_target_foreground(app_name: str, timeout: float = 2.0) -> int:
    """Resolve the named app; macOS AX can safely act on it behind other apps.

    On macOS, observe only the explicitly requested process and require a
    usable Accessibility window. This avoids stealing focus while the owner
    keeps working in another app. Other platforms still require a verified
    foreground target because their dispatcher operates in global input space.
    """
    try:
        from core import screenview
        candidates = appidentity.running(app_name, include_self=False)
        target_pids = {int(getattr(item, "pid", 0) or 0) for item in candidates}
        deadline = time.monotonic() + max(0.0, min(5.0, float(timeout)))
        while True:
            if screenview._OS == "mac":
                for pid in target_pids:
                    if not pid:
                        continue
                    try:
                        view = screenview.look_application(pid, app_name,
                                                           budget_s=0.5)
                    except Exception:
                        continue
                    if (view.source == "ax" and not view.degraded
                            and int(view.pid or 0) == pid):
                        return pid
                if time.monotonic() >= deadline:
                    return 0
                time.sleep(0.05)
                continue
            # NSWorkspace's frontmostApplication can briefly return no PID on
            # a worker thread while the AX scan still identifies the active
            # app. Prefer the same View that will drive the planner, then use
            # the cheap foreground query as a fallback.
            try:
                view = screenview.look(budget_s=0.35, allow_ocr=False)
                pid = int(view.pid or 0)
            except Exception:
                pid = 0
            if not pid:
                pid = int(screenview.foreground_pid() or 0)
            if pid and pid in target_pids:
                return pid
            if time.monotonic() >= deadline:
                return 0
            time.sleep(0.05)
    except Exception:
        return 0


def _computer_control_dispatch(
    parameters: dict,
    response=None,
    player=None,
    session_memory=None,
    *,
    _approved_external_transfer: bool = False,
) -> str:
    """
    Dispatch table for all computer control actions.

    parameters keys (all optional unless noted):
      action        : (required) one of the actions listed below
      text          : text to type or paste
      x, y          : screen coordinates
      button        : 'left' | 'right' (default: left)
      keys          : hotkey string, e.g. 'ctrl+c'
      key           : single key name, e.g. 'enter'
      direction     : 'up' | 'down' | 'left' | 'right'
      amount        : scroll amount (default: 3)
      seconds       : wait duration
      title         : window title fragment for focus_window
      description   : natural-language element description for screen_find/click
      type          : data type for random_data
      field         : memory field name for user_data
      clear_first   : bool, clear field before typing (default: true)
      path          : save path for screenshot (must be inside home dir)

    Actions:
      type          — type text at cursor
      smart_type    — clear field + type (clipboard-backed)
      click         — left click
      double_click  — double left click
      right_click   — right click
      move          — move mouse
      drag          — click-drag between two points
      hotkey        — key combination
      press         — single key
      scroll        — scroll the wheel
      copy          — read clipboard
      paste         — write + paste clipboard
      screenshot    — capture screen (safe path only)
      wait          — sleep N seconds
      clear_field   — select-all + delete
      focus_window  — bring window to foreground
      screen_find   — AI element finder (returns x,y)
      screen_click  — AI element finder + click
      random_data   — generate fake form data
      user_data     — pull real data from memory
    """
    params = dict(parameters or {})
    action = params.get("action", "").lower().strip()

    if not action:
        return "No action specified for computer_control."

    if player:
        # Terminal, not the HUD: the activity log is for the conversation and
        # for problems, not a receipt for every keystroke. See
        # core/outcome.is_problem().
        print(f"[ComputerControl] {action}")

    if action in ("computer_use", "openai_computer_use"):
        # Do not duplicate the user's prompt or any screen-derived text in logs.
        print(f"[ComputerControl] ▶ {action} [task redacted]")
    else:
        print(f"[ComputerControl] ▶ {action} [arguments redacted]")

    try:

        local_calculator = False
        if action in {"computer_use", "openai_computer_use"}:
            target_name = str(params.get("target_app") or params.get("app_name") or "").strip().casefold()
            try:
                from core.calculator_ax import parse_calculator_task, parse_product
                from core.screenview import _OS as _screen_os
                goal = str(params.get("text") or params.get("description")
                           or params.get("task") or "")
                foreground_app = ""
                if not target_name:
                    try:
                        from core.authorization import frontmost_app_name
                        foreground_app = frontmost_app_name().casefold()
                    except Exception:
                        pass
                local_calculator = (
                    _screen_os == "mac"
                    and ((target_name == "calculator" and parse_product(goal) is not None)
                         or (not target_name and (
                             parse_calculator_task(goal) is not None
                             or (foreground_app == "calculator" and parse_product(goal) is not None)
                         )))
                )
                if local_calculator and not target_name:
                    # An explicit Calculator phrase or the verified foreground
                    # Calculator keeps a follow-up calculation on the local AX
                    # path even when the model omitted target_app.
                    params["target_app"] = "Calculator"
                    params["text"] = goal
            except Exception:
                local_calculator = False
        if (action in {"computer_use", "openai_computer_use", "screen_find", "screen_click"}
                and not _approved_external_transfer and not local_calculator):
            from core import authorization, confirm
            transfer_scope = authorization.screen_share_scope(action, params)
            session_screen_grant = authorization.has_session_grant(
                "screen_share", transfer_scope)
            if session_screen_grant:
                authorization.record_decision(
                    "screen_share", transfer_scope, "session_grant_used",
                    title="Codex computer use")
        else:
            transfer_scope = None
            session_screen_grant = False
        if (action in {"computer_use", "openai_computer_use", "screen_find", "screen_click"}
                and not _approved_external_transfer and not local_calculator
                and not session_screen_grant):
            from core import confirm
            if confirm.pending_title():
                return "Another confirmation is already waiting on the HUD; resolve it before requesting visual computer use."
            goal = str(params.get("text") or params.get("description") or "").strip()
            title = "Send screen context for computer use"
            detail = ("After you confirm, Mark will capture the requested screen or Accessibility context and send it "
                      "to the configured external AI service to plan the task. Confirm only if you want this screen "
                      "content shared. Task: " + goal[:180])

            def run_approved():
                approved_actions = {"openai_computer_use", "screen_find", "screen_click"}
                if action in approved_actions:
                    from core.native_desktop import owner_lease
                    with _user_interrupt_event(player) as cancelled:
                        with owner_lease(cancel_event=cancelled) as check:
                            check()
                            result = _computer_control_dispatch(
                                params, response=response, player=player,
                                session_memory=session_memory,
                                _approved_external_transfer=True,
                            )
                            check()
                            return result
                return _computer_control_dispatch(
                    params, response=response, player=player,
                    session_memory=session_memory,
                    _approved_external_transfer=True,
                )

            def report(result):
                speak = getattr(player, "request_say", None) if player is not None else None
                if callable(speak):
                    speak("[APPROVED COMPUTER TASK FINISHED] Tell the user in one short sentence that the approved visual task ended. Result: "
                          + outcome.untrusted("computer-task-result", str(result)[:1800]))

            return confirm.request(
                key="external_screen_transfer", title=title, detail=detail,
                run=run_approved, report=report,
                on_cancel=lambda: getattr(player, "write_log", lambda *_: None)(
                    "SYS: External screen transfer cancelled; no screenshot or Accessibility context was sent."),
                authorization_scope={"capability": "screen_share", "scope": transfer_scope},
            )

        if local_calculator:
            # Exact Calculator multiplication is a local AX workflow. It needs
            # neither a screenshot nor a Codex/API request; every real key is
            # pressed through Calculator's Accessibility tree and independently
            # checked against the resulting display. The observer emits only
            # the passive ghost cursor for successfully dispatched AXPresses.
            from core.calculator_ax import CalculatorError, execute as execute_product, parse_product
            from core import screenview
            from core.native_desktop import owner_lease

            product = parse_product(
                params.get("text") or params.get("description") or params.get("task") or "")
            if product is None:
                return outcome.failed("calculator_ax", "the request was not one exact multiplication")
            target_name = "Calculator"
            dispatch = getattr(player, "run_tool", None) if player is not None else None
            if not callable(dispatch):
                return outcome.failed("calculator_ax", "the application dispatcher is unavailable",
                                      app=target_name)
            opened = dispatch("open_app", {"app_name": target_name})
            if outcome.is_problem(opened):
                return opened
            target_pid = _wait_for_explicit_target_foreground(target_name)
            if not target_pid:
                reason = "Calculator did not expose an inspectable Accessibility window"
                try:
                    from core.platform_support import macos_permissions
                    accessibility = macos_permissions().get("accessibility")
                    if accessibility is False:
                        reason = ("Calculator was opened, but macOS Accessibility permission is not "
                                  "available to the running Thozha process. No Calculator control was pressed.")
                    elif accessibility is None:
                        reason = ("Calculator was opened, but Thozha could not verify Accessibility access "
                                  "for the running process. No Calculator control was pressed.")
                except Exception:
                    pass
                return outcome.failed("calculator_ax", reason, app=target_name)

            dispatched = []
            try:
                with _user_interrupt_event(player) as cancel_event:
                    with owner_lease(cancel_event=cancel_event) as check:
                        result = execute_product(
                            product,
                            pid=target_pid,
                            observe=lambda: screenview.look_application(
                                target_pid, target_name, budget_s=0.7),
                            check=check,
                            pause=time.sleep,
                            observer=_pointer_observer(player),
                            dispatched=dispatched.append,
                        )
            except CalculatorError as exc:
                detail = ("The operation stopped after partial Calculator input; "
                          "the displayed result was not verified.") if dispatched else str(exc)
                return outcome.failed("calculator_ax", detail, app=target_name,
                                      actions_dispatched=len(dispatched))
            except Exception as exc:
                detail = ("The operation stopped after partial Calculator input; "
                          "the displayed result was not verified.") if dispatched else (
                              f"The Calculator action could not start ({type(exc).__name__}).")
                return outcome.failed("calculator_ax", detail, app=target_name,
                                      actions_dispatched=len(dispatched))
            return outcome.done(
                "calculator_ax", app=target_name,
                expression=f"{product.left}×{product.right}", result=result,
                verified=True,
            )

        if action == "computer_use":
            from core.codex_computer_use import run_codex_cli_computer_use
            goal = params.get("text") or params.get("description") or ""
            target_app = str(params.get("target_app") or params.get("app_name") or "").strip()
            target_pid = 0
            if target_app:
                dispatch = getattr(player, "run_tool", None) if player is not None else None
                if not callable(dispatch):
                    return outcome.failed("computer_use", "the app dispatcher is unavailable",
                                          app=target_app)
                opened = dispatch("open_app", {"app_name": target_app})
                if outcome.is_problem(opened):
                    return opened
                target_pid = _wait_for_explicit_target_foreground(target_app)
                if not target_pid:
                    reason = (f"{target_app} was opened, but its foreground process could not be verified")
                    if target_app.casefold() == "calculator":
                        try:
                            from core.platform_support import macos_permissions
                            accessibility = macos_permissions().get("accessibility")
                            if accessibility is False:
                                reason = ("Calculator was opened, but macOS Accessibility permission is not "
                                          "available to the running Thozha process. No Calculator control was pressed.")
                            elif accessibility is None:
                                reason = ("Calculator was opened, but Thozha could not verify Accessibility access "
                                          "for the running process. No Calculator control was pressed.")
                        except Exception:
                            pass
                    return outcome.failed(
                        "computer_use",
                        reason,
                        app=target_app,
                    )
            with _user_interrupt_event(player) as cancel_event:
                run_kwargs = {"player": player, "cancel_event": cancel_event}
                if target_app and target_pid:
                    run_kwargs.update(target_app=target_app, target_pid=target_pid)
                if session_screen_grant and transfer_scope is not None:
                    from core import authorization
                    run_kwargs["transfer_check"] = lambda: authorization.has_session_grant(
                        "screen_share", transfer_scope)
                return run_codex_cli_computer_use(str(goal), **run_kwargs)

        if action == "openai_computer_use":
            from core.computer_use_openai import run_configured_computer_use
            goal = params.get("text") or params.get("description") or ""
            with _user_interrupt_event(player) as cancel_event:
                run_kwargs = {"player": player, "cancel_event": cancel_event}
                if session_screen_grant and transfer_scope is not None:
                    from core import authorization
                    run_kwargs["transfer_check"] = lambda: authorization.has_session_grant(
                        "screen_share", transfer_scope)
                return run_configured_computer_use(
                    str(goal), **run_kwargs)

        if action == "type":
            target_app = str(params.get("target_app") or "").strip()
            if target_app:
                return _type_into_named_app(params.get("text", ""), target_app, player=player)
            return _type(params.get("text", ""), player=player)

        if action == "smart_type":
            return _smart_type(
                params.get("text", ""),
                clear_first=params.get("clear_first", True),
            )

        if action in ("click", "left_click"):
            return _click(params.get("x"), params.get("y"), "left", 1, player=player)

        if action == "double_click":
            return _click(params.get("x"), params.get("y"), "left", 2, player=player)

        if action == "right_click":
            return _click(params.get("x"), params.get("y"), "right", 1, player=player)

        if action == "move":
            return _move(params.get("x", 0), params.get("y", 0), player=player)

        if action == "drag":
            return _drag(
                params.get("x1", 0), params.get("y1", 0),
                params.get("x2", 0), params.get("y2", 0), player=player,
            )

        if action == "hotkey":
            raw  = params.get("keys", "")
            keys = [k.strip() for k in raw.split("+")] if isinstance(raw, str) else raw
            return _hotkey(*keys)

        if action == "press":
            return _press(params.get("key", "enter"))

        if action == "scroll":
            return _scroll(
                direction=params.get("direction", "down"),
                amount=params.get("amount", 3), player=player,
            )

        if action == "copy":
            return _clipboard_get()

        if action == "paste":
            return _clipboard_paste(params.get("text", ""))

        if action == "screenshot":
            return _screenshot(params.get("path"))

        if action == "screen_find":
            coords = _screen_find(params.get("description", ""))
            return f"{coords[0]},{coords[1]}" if coords else "NOT_FOUND"

        if action == "screen_click":
            desc   = params.get("description", "")
            coords = _screen_find(desc)
            if coords:
                # Fresh occlusion check: refuse (do not guess) if the topmost
                # window at the point is another surface of the assistant.
                try:
                    from core import screenview
                    top = screenview.window_pid_at(int(coords[0]), int(coords[1]))
                    if top and screenview.is_own_pid(top):
                        return (f"Screen click for '{desc}' NOT dispatched: a Thozha window "
                                f"is on top of ({coords[0]}, {coords[1]}). Nothing was clicked; "
                                f"move or close it, or use the desktop_agent tool.")
                except Exception:
                    pass
                time.sleep(0.2)
                result = _click(x=coords[0], y=coords[1], player=player)
                return f"Screen click for '{desc}': {result}"
            return f"Element not found on screen: '{desc}'"

        if action == "wait":
            secs = float(params.get("seconds", 1.0))
            secs = min(secs, 30.0)
            time.sleep(secs)
            return f"Waited {secs}s"

        if action == "clear_field":
            return _clear_field()

        if action == "focus_window":
            return _focus_window(params.get("title", ""))

        if action in ("close_app", "close_application", "quit_app"):
            return _close_app(
                params.get("app_name") or params.get("text") or "",
                confirmed_index=params.get("confirmed"),
            )

        if action == "random_data":
            dt     = params.get("type", "name")
            result = _random_data(dt)
            print(f"[ComputerControl] 🎲 random {dt} → {result}")
            return result

        if action == "user_data":
            field   = params.get("field", "name")
            profile = _user_profile()
            value   = profile.get(field, "")
            if not value:
                value = _random_data(field)
                print(f"[ComputerControl] ⚠️ No '{field}' in memory, using random: {value}")
            return value

        return f"Unknown action: '{action}'"

    except Exception as e:
        print(f"[ComputerControl] ❌ {action} failed ({type(e).__name__}); details redacted.")
        if action == "computer_use" and local_calculator:
            # The deterministic local Calculator path returns deliberately
            # user-safe status details (for example, Accessibility is denied,
            # the AX target went stale, or another desktop task owns input).
            # Preserve those details so a failed action is actionable instead
            # of collapsing into the generic redacted ComputerUseError text.
            try:
                from core.computer_use_openai import ComputerUseError
                if isinstance(e, ComputerUseError):
                    return outcome.failed("computer_use", str(e)[:500])
            except Exception:
                pass
        return outcome.failed("computer_control", f"{type(e).__name__}; error details redacted")


def computer_control(parameters: dict, response=None, player=None,
                     session_memory=None) -> str:
    """Serialize synthetic input with the native desktop owner."""
    params = parameters or {}
    action = str(params.get("action") or "").lower().strip()
    external = {"computer_use", "openai_computer_use", "screen_find", "screen_click"}
    if action in external:
        return _computer_control_dispatch(params, response, player, session_memory)
    input_actions = {"type", "smart_type", "click", "left_click", "double_click",
                     "right_click", "move", "drag", "hotkey", "press", "scroll",
                     "paste", "clear_field", "focus_window", "close_app"}
    if action not in input_actions:
        return _computer_control_dispatch(params, response, player, session_memory)
    try:
        from core.native_desktop import owner_lease
        with _user_interrupt_event(player) as cancelled:
            with owner_lease(cancel_event=cancelled) as check:
                check()
                result = _computer_control_dispatch(params, response, player, session_memory)
                check()
                return result
    except Exception as exc:
        return outcome.failed("computer_control", f"{type(exc).__name__}; error details redacted")


# ── Tool declaration (auto-discovered by core/action_loader.py) ──────────────
TOOL = {
    "name": "computer_control",
    "tier": "core",
    "brief": ("Control the desktop. On macOS, prefer exact Accessibility controls; native AXPress "
              "does not move the user's pointer. Screenshot-coordinate pointer fallback is off "
              "until explicitly enabled in Controls."),
    "description": (
        "Computer control includes typing, hotkeys, screen inspection, and closing applications. "
        "On macOS, exact Accessibility controls are activated with AXPress and the passive ghost "
        "cursor reports the successful action without moving the user's physical pointer. "
        "For simple local operations, use the matching direct action: open_app to launch, "
        "window_control to switch, and action='type' for a safe focused text field. Set "
        "target_app when the focused field belongs to a named app; Mark opens it and types "
        "through that app's own Accessibility tree. On macOS, "
        "type first uses AXSelectedText on the focused control, without keyboard injection; "
        "the frontmost Calculator also handles a bare calculation locally. For follow-up "
        "arithmetic after opening Calculator, pass target_app='Calculator'; exact products "
        "use the local AX workflow even if the HUD has focus. Do not use the screenshot "
        "planner just to launch, switch, or type into a known focused field. "
        "Screenshot-coordinate mouse actions fail closed unless Physical Pointer Fallback is "
        "enabled in Controls. "
        "For an exact Calculator multiplication (including 'do 45*13'), call computer_use "
        "with target_app='Calculator'. Mark executes bounded products locally through AX; "
        "they do not need screenshot sharing. To find, point to, explain, open or operate "
        "controls in any app, use the desktop_agent tool instead: it works from the "
        "Accessibility tree without screenshots. Use computer_use only as the visual "
        "fallback when desktop_agent reports Accessibility was insufficient; it requests "
        "approval before sending a screenshot to Codex. "
        "For an explicitly requested Codex CLI screenshot-driven visual session, call "
            "action='computer_use' with the complete task in 'text'. It uses the "
        "existing signed-in Codex CLI (no API key); screenshots are sent to the Codex "
        "service. Set target_app when the task names an application so Mark brings it "
        "forward before the first screenshot. Mark dispatches returned actions through "
        "its single native screenact/Accessibility dispatcher. "
        "dispatcher. For OpenAI Responses Computer Use via a "
            "separate API key, use action='openai_computer_use'. "
        "Use action='close_app' with 'app_name' whenever the user asks to "
        "close, quit or exit a program - 'close Spotify', 'quit Chrome', "
        "'Ferme Steam', 'Schließ Word', 'Discord'u kapat' - in any language. "
        "Closing a program is ALWAYS this tool, even when a plugin deals with "
        "that program (a game updater for Steam, a music plugin for Spotify): "
        "those plugins do their own jobs, they do not close the program. "
        "Always name the application in 'app_name'; there is no action that "
        "closes 'whatever is in front', because that is usually the assistant. "
        "To OPEN an application use the open_app tool instead. "
        "Read the status the tool returns: 'done' means it was confirmed, "
        "'unverified' means it was requested and could NOT be confirmed - say "
        "so rather than claiming success - and 'ask' means nothing was done "
        "and the question must go to the user first."
    ),
    # Used in place of `description` only when a small model is on a tool
    # budget - Gemini still gets the full text. See providers/schema.py.
    "brief": (
        "Controls the computer. Use open_app to launch, window_control to switch, and action='type' with target_app for a safe focused field in a named app. For arithmetic, call action='computer_use' with target_app='Calculator'; exact products (including 'do 45*13') use local AX without screenshot consent. To find, point to, explain or operate controls in any app use desktop_agent (Accessibility, no screenshot); computer_use is the consented visual fallback. Native AXPress and the ghost cursor work without moving the physical mouse."
    ),
    "parameters": {
        "type": "OBJECT",
        "properties": {
            "action": {
                "type": "STRING",
                "enum": ["type", "smart_type", "click", "left_click", "double_click",
                         "right_click", "hotkey", "press", "move", "drag", "scroll",
                         "copy", "paste", "screenshot", "wait", "clear_field",
                         "focus_window", "close_app", "close_application", "quit_app",
                         "screen_find", "screen_click", "random_data", "user_data",
                         "computer_use", "openai_computer_use"],
                "description": "type | smart_type | click | double_click | right_click | hotkey | press | scroll | move | copy | paste | screenshot | wait | clear_field | focus_window | close_app | screen_find | screen_click | random_data | user_data | computer_use (Codex CLI, no API key) | openai_computer_use (Responses API key required)"
            },
            "app_name": {
                "type": "STRING",
                "description": (
                    "For close_app: the application to close, named as the "
                    "user said it. Any application running on the machine "
                    "works - there is no fixed list. Never leave this empty."
                )
            },
            "target_app": {
                "type": "STRING",
                "description": (
                    "Optional exact target application. For type, use this to open/focus the "
                    "named app and insert text into its focused safe field through Accessibility. "
                    "For computer_use, this scopes the visual task to the named app."
                )
            },
            "confirmed": {
                "type": "BOOLEAN",
                "description": (
                    "For close_app: set true only after the tool asked which "
                    "application was meant AND the user answered. Pass their "
                    "answer in 'app_name'."
                )
            },
            "text": {
                "type": "STRING",
                "description": "For type/paste: text to enter. For computer_use/openai_computer_use: the complete user-authorized visual task. computer_use uses the signed-in Codex CLI; openai_computer_use uses the configured OpenAI API key."
            },
            "x": {
                "type": "INTEGER",
                "description": "X coordinate"
            },
            "y": {
                "type": "INTEGER",
                "description": "Y coordinate"
            },
            "keys": {
                "type": "STRING",
                "description": "Key combination e.g. 'ctrl+c'"
            },
            "key": {
                "type": "STRING",
                "description": "Single key e.g. 'enter'"
            },
            "direction": {
                "type": "STRING",
                "description": "up | down | left | right"
            },
            "amount": {
                "type": "INTEGER",
                "description": "Scroll amount (default: 3)"
            },
            "seconds": {
                "type": "NUMBER",
                "description": "Seconds to wait"
            },
            "title": {
                "type": "STRING",
                "description": "Window title for focus_window"
            },
            "description": {
                "type": "STRING",
                "description": "Element description for screen_find/screen_click"
            },
            "type": {
                "type": "STRING",
                "description": "Data type for random_data"
            },
            "field": {
                "type": "STRING",
                "description": "Field for user_data: name|email|city"
            },
            "clear_first": {
                "type": "BOOLEAN",
                "description": "Clear field before typing (default: true)"
            },
            "path": {
                "type": "STRING",
                "description": "Save path for screenshot"
            }
        },
        "required": [
            "action"
        ]
    },
    "handler": computer_control,
}
