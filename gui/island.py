"""Thozha Island — the persistent ambient presence in the notch.

Lifecycle (why the 5.0-phase-1 island "appeared and disappeared"):

* The resting shape was exactly the notch's size and painted black with no
  content, so at rest it was literally invisible; it only "appeared" during
  activity.  The resting island now has small shoulders and a status mark.
* ``setWindowFlag()`` was called on every expand/collapse.  On macOS that
  destroys and recreates the native NSWindow, dropping our window level and
  Space behaviour — the window could vanish behind the menu bar or from other
  Spaces.  The window is now created once, never re-flagged, and a watchdog
  re-asserts its level/visibility after Space, fullscreen, display or wake
  changes.
* Hover used Qt enter/leave against a mask that was resized every animation
  frame, so the shape shrinking under the pointer produced leave→collapse→
  enter loops.  Hover is now decided by polling the global pointer against
  *stable target regions* through one state machine (``HoverMachine``).

Everything shown is real: bars only follow the real mic/playback level, tasks
come from task-engine events, and approval only explains — the existing
confirmation gate still decides.
"""
from __future__ import annotations

import math
import time

from PyQt6.QtCore import Qt, QTimer, QRect, QRectF, QPointF, pyqtSignal
from PyQt6.QtGui import (QColor, QPen, QPainter, QPainterPath, QFont, QFontMetrics,
                         QGuiApplication, QCursor, QRegion, QLinearGradient)
from PyQt6.QtWidgets import QWidget, QLineEdit

from gui.island_motion import Spring, HoverMachine, display_state

# ── design tokens ───────────────────────────────────────────────────────────

def _accent_from_config() -> QColor:
    """Pearl-silver by default; amber (or any hex) is an optional theme
    via config "island_accent"."""
    try:
        from memory.config_manager import load_api_keys
        v = str(load_api_keys().get("island_accent", "pearl") or "pearl").lower()
    except Exception:
        v = "pearl"
    named = {"pearl": QColor(226, 230, 238), "amber": QColor(255, 179, 64),
             "blue": QColor(120, 170, 255), "mint": QColor(130, 225, 190)}
    if v in named:
        return named[v]
    c = QColor(v)
    return c if c.isValid() else named["pearl"]


def _glow_config():
    try:
        from memory.config_manager import load_api_keys
        c = load_api_keys() or {}
    except Exception:
        c = {}
    name = str(c.get("island_glow", "pearl")).lower()
    col = None if name == "off" else (GLOW_COLOURS.get(name) or QColor(name))
    if col is not None and not col.isValid():
        col = GLOW_COLOURS["pearl"]
    try:
        k = max(0.2, min(2.0, float(c.get("island_glow_intensity", 1.0))))
    except Exception:
        k = 1.0
    style = str(c.get("island_glow_style", "rim")).lower()
    if style not in GLOW_STYLES:
        style = "rim"
    return col, k, style


GLOW_COLOURS = {"pearl": QColor(232, 236, 244), "champagne": QColor(240, 226, 200),
                "white": QColor(255, 255, 255), "amber": QColor(255, 179, 64)}
# Each style = list of (band width px beyond the contour, peak alpha).  Bands
# are stroked around the WHOLE contour and clipped to outside the black
# shape, so light is evenly distributed along the edge: no hotspot, no
# ellipse, no spill onto the app below.
GLOW_STYLES = {
    "hairline": [(1.5, 0.55)],                                  # A: crisp, tight
    "rim":      [(1.5, 0.30), (3.5, 0.16), (6.0, 0.07)],        # B: soft 6px falloff
    "lip":      [(1.5, 0.34), (3.0, 0.16), (4.5, 0.06)],        # C: bottom + corners only
}


def paint_contour_glow(p: QPainter, path: QPainterPath, canvas: QRectF, g: float,
                       style: str, col: QColor, k: float):
    """Uniform light in the displayable pixels hugging the notch contour.
    Layered strokes centred on the contour, clipped to outside the shape, so
    the black surface itself is never lightened."""
    if g <= 0.002 or col is None:
        return
    p.save()
    outside = QPainterPath(); outside.addRect(canvas)
    clip = outside.subtracted(path)
    if style == "lip":
        # only the lower edge and its corners: drop the top 55% of the shape
        b = path.boundingRect()
        keep = QPainterPath(); keep.addRect(QRectF(canvas.left(), b.top() + b.height() * 0.55,
                                                  canvas.width(), canvas.height()))
        clip = clip.intersected(keep)
    p.setClipPath(clip)
    p.setBrush(Qt.BrushStyle.NoBrush)
    for width, alpha in reversed(GLOW_STYLES.get(style, GLOW_STYLES["rim"])):
        c = QColor(col); c.setAlphaF(max(0.0, min(1.0, alpha * g * k)))
        pen = QPen(c, width * 2.0)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        p.drawPath(path)
    p.restore()


GLOW_COLOUR, GLOW_INTENSITY, GLOW_STYLE = _glow_config()
ACCENT = _accent_from_config()        # pearl silver unless the user picks a theme
PEARL = QColor(236, 239, 246)
TEXT = QColor(245, 245, 247)
TEXT_2 = QColor(235, 235, 245, 158)    # secondary label (Apple-like 60%)
TEXT_3 = QColor(235, 235, 245, 92)
FILL = QColor(255, 255, 255, 20)
FILL_HI = QColor(255, 255, 255, 34)
HAIR = QColor(255, 255, 255, 22)
ERR = QColor(255, 105, 97)
OK = QColor(98, 214, 140)
SURFACE = QColor(0, 0, 0)

# Visual timing (measured starting points, see docs): speech-glow release,
# post-response hold, stale-thinking guard.
VOICE_RELEASE_S = 1.0
RESPONSE_HOLD_S = 2.0
THINKING_STALE_S = 45.0
COMPACT_W = {"done": 320, "approval": 420, "offline": 200}
OPEN_W, OPEN_H = 480, 286          # OPEN_H: legacy max; real height is content-aware
OPEN_BODY_MIN, OPEN_BODY_MAX = 40, 176
SHOULDER = 22                          # resting wings either side of the notch
_BAR_COUNT = 9


def notch_geometry():
    """(screen_x, screen_w, notch_x, notch_w, notch_h) in points for the
    display that has a physical notch, else None — from AppKit's auxiliary
    top areas, no model table."""
    try:
        from AppKit import NSScreen
        for s in NSScreen.screens():
            if not hasattr(s, "auxiliaryTopLeftArea"):
                continue
            left, right = s.auxiliaryTopLeftArea(), s.auxiliaryTopRightArea()
            if left.size.width <= 0 or right.size.width <= 0:
                continue
            f = s.frame()
            nx = left.origin.x + left.size.width
            nw = right.origin.x - nx
            nh = max(left.size.height, s.safeAreaInsets().top)
            if nw > 40 and nh > 10:
                return (f.origin.x, f.size.width, nx, nw, nh)
    except Exception:
        pass
    return None


def reduced_motion() -> bool:
    try:
        from AppKit import NSWorkspace
        return bool(NSWorkspace.sharedWorkspace()
                    .accessibilityDisplayShouldReduceMotion())
    except Exception:
        return False


def _font(size: float, weight=QFont.Weight.Medium) -> QFont:
    f = QFont(".AppleSystemUIFont")
    f.setPointSizeF(size)
    f.setWeight(weight)
    return f


class ThozhaIsland(QWidget):
    """Frameless, non-activating, always-present top-of-screen assistant."""

    open_workspace = pyqtSignal()
    open_task = pyqtSignal(str)
    submit_text = pyqtSignal(str)
    request_interrupt = pyqtSignal()
    request_mute = pyqtSignal()

    CANVAS_W, CANVAS_H = 600, 380        # fixed native window; only paint moves

    def __init__(self, parent=None, *, mode: str = "auto",
                 hover_delay: float = 0.12, collapse_grace: float = 0.38):
        # Created ONCE with final flags.  Never call setWindowFlag later.
        super().__init__(parent, Qt.WindowType.FramelessWindowHint
                         | Qt.WindowType.WindowStaysOnTopHint
                         | Qt.WindowType.Tool
                         | Qt.WindowType.NoDropShadowWindowHint)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating)
        self.setAttribute(Qt.WidgetAttribute.WA_MacAlwaysShowToolWindow)
        self.setFocusPolicy(Qt.FocusPolicy.ClickFocus)
        self.setMouseTracking(True)
        self._hot_pt = None
        self._mode = mode
        self._notch = notch_geometry() if mode in ("auto", "notch") else None
        self._reduce = reduced_motion()

        # runtime truth
        self.state = "collapsed"
        self._conv: str | None = None      # listening / thinking / speaking / None
        self._offline = False
        self._approval = False
        self._approval_detail = ""
        self._done_until = 0.0
        self._done_ok = True
        self._level = 0.0
        self._level_at = 0.0
        self._bars = [0.0] * _BAR_COUNT
        self._phase = 0.0
        self._line = ""
        self._you = ""
        self._reply = ""
        self._tasks: dict[str, dict] = {}
        self._view = "chat"                # expanded view: chat | activity
        self._glow = 0.0                   # whole-surface illumination 0..1
        self._gcol, self._gk, self._gstyle = GLOW_COLOUR, GLOW_INTENSITY, GLOW_STYLE
        self._preview_until = 0.0          # Appearance-settings live preview
        self._open_target = 0.0            # content-aware open height (0 = unmeasured)
        self._scroll = 0.0                 # reply scroll offset (px)
        self._follow = True                # stick to the newest text while streaming
        self._flash = 0.0                  # completion flash
        self._floor = 0.02                 # adaptive mic noise floor
        self._voice_at = 0.0               # last time real speech energy was seen
        self._conv_at = time.monotonic()   # last conversation-state update
        self._mic_ok = True
        self._muted = False
        self._name_lc = "thozha"

        # interaction
        self.hover = HoverMachine(delay=hover_delay, grace=collapse_grace)
        self._near = 0.0                   # proximity 0..1 (real pointer distance)
        self._pressed_inside = False

        # motion: shape + content opacity
        rw, rh = self._rest_size()
        self._w = Spring(rw, 380, 1.0)
        self._h = Spring(rh, 380, 1.0)
        self._rad = Spring(10.0, 380, 1.0)
        self._content = Spring(0.0, 700, 1.0)    # expanded-content opacity
        self._compact = Spring(0.0, 700, 1.0)    # compact-row opacity
        self._open_drawn = False                 # shape currently targeting open

        self._timer = QTimer(self)
        self._timer.setTimerType(Qt.TimerType.PreciseTimer)
        self._timer.setInterval(8)              # ≤120 Hz while something moves
        self._timer.timeout.connect(self._tick)
        self._last = time.monotonic()
        self.frame_times: list[float] = []       # measured, for diagnostics

        self._poll = QTimer(self)               # pointer polling: 30 Hz, trivial cost
        self._poll.setInterval(33)
        self._poll.timeout.connect(self._poll_pointer)

        self._watch = QTimer(self)              # lifecycle watchdog
        self._watch.setInterval(3000)
        self._watch.timeout.connect(self._ensure_present)

        self._input = QLineEdit(self)
        self._input.setPlaceholderText("Ask anything…")
        self._input.setFrame(False)
        self._input.setAttribute(Qt.WidgetAttribute.WA_MacShowFocusRect, False)
        self._input.setStyleSheet(
            "QLineEdit{background:transparent;color:#f5f5f7;border:none;"
            "padding:0 2px;font-size:13px;selection-background-color:#5a5f6b;"
            "selection-color:#000;}")
        self._input.returnPressed.connect(self._send_input)
        self._input.hide()

        # Content-aware height is re-measured on a short debounce, so streamed
        # tokens never resize the panel per token — only per meaningful change.
        self._measure_t = QTimer(self)
        self._measure_t.setSingleShot(True)
        self._measure_t.setInterval(220)
        self._measure_t.timeout.connect(self._remeasure)

        app = QGuiApplication.instance()
        if app is not None:
            for sig in ("screenAdded", "screenRemoved", "primaryScreenChanged"):
                try:
                    getattr(app, sig).connect(lambda *_: QTimer.singleShot(400, self._replace))
                except Exception:
                    pass
        self._place()
        self._apply_state()

    # ── placement & lifecycle ──────────────────────────────────────────────

    def _rest_size(self):
        # Resting must be EXACTLY the physical notch width/height — zero
        # extra geometry, no shoulders, no status mark.  The invisible
        # interaction region (used by the hover machine) is larger than the
        # visible shape and is defined in _rest_region().
        if self._notch:
            return self._notch[3], self._notch[4]
        return 132.0, 30.0

    def _top_inset(self) -> float:
        return self._notch[4] if self._notch else 0.0

    def _place(self):
        scr = QGuiApplication.primaryScreen()
        g = scr.availableGeometry() if scr else None
        full = scr.geometry() if scr else None
        if self._notch:
            _, _, nx, nw, _ = self._notch
            x, y = int(nx + nw / 2 - self.CANVAS_W / 2), 0
        elif g is not None:
            if self._mode in ("top-right", "corner"):
                x, y = g.right() - self.CANVAS_W - 8, g.top() + 8
            elif self._mode == "top-left":
                x, y = g.left() + 8, g.top() + 8
            else:
                x, y = full.center().x() - self.CANVAS_W // 2, g.top() + 8
        else:
            x, y = 0, 0
        self.setGeometry(x, y, self.CANVAS_W, self.CANVAS_H)
        self._update_mask()

    def _replace(self):
        """Display configuration changed: re-read the notch and re-pin."""
        self._notch = notch_geometry() if self._mode in ("auto", "notch") else None
        rw, rh = self._rest_size()
        if not self.hover.is_open and self.state == "collapsed":
            self._w.snap(rw)
            self._h.snap(rh)
        self._place()
        self._apply_state()
        self._ensure_present()

    def showEvent(self, e):
        super().showEvent(e)
        self._native_level()
        if not self._poll.isActive():
            self._poll.start()
        if not self._watch.isActive():
            self._watch.start()

    def _ensure_present(self):
        """Keep the island alive regardless of assistant activity: re-show if
        something hid it and re-assert native level after Space/wake."""
        if not self.isVisible():
            self.show()
        self._native_level()

    def _native_level(self):
        try:
            import objc
            from AppKit import (NSWindowCollectionBehaviorCanJoinAllSpaces as A,
                                NSWindowCollectionBehaviorStationary as S,
                                NSWindowCollectionBehaviorFullScreenAuxiliary as F,
                                NSWindowCollectionBehaviorIgnoresCycle as C)
            win = objc.objc_object(c_void_p=int(self.winId())).window()
            if win is None:
                return
            if win.level() != 27:
                win.setLevel_(27)                 # above status bar (25)
            win.setCollectionBehavior_(A | S | F | C)
            win.setHasShadow_(False)
            win.setHidesOnDeactivate_(False)
            try:
                win.setBecomesKeyOnlyIfNeeded_(True)
            except Exception:
                pass
        except Exception:
            pass

    # ── stable regions (never the animated shape) ─────────────────────────

    def _rect_for(self, w: float, h: float) -> QRectF:
        return QRectF((self.CANVAS_W - w) / 2.0, 0.0, w, h)

    def _rest_region(self) -> QRectF:
        # Invisible interaction region: wider than the visible notch so hover
        # is discoverable, but the VISIBLE shape itself remains EXACTLY the
        # physical notch geometry.
        w, h = (self._notch[3], self._notch[4]) if self._notch else (132.0, 30.0)
        interact_w = w + 120      # 60 pt left + 60 pt right hover zone
        return self._rect_for(interact_w, h + 16).adjusted(-4, 0, 4, 4)

    def _open_region(self) -> QRectF:
        # the open panel plus a bridge back to the notch and a 14 pt margin
        return self._rect_for(OPEN_W, self._open_h()).adjusted(-14, 0, 14, 18)

    # ── content-aware layout ───────────────────────────────────────────────
    #   inset │ header 28 │ 12 │ body (clamped) │ [task row 42] │ 10 │ composer 38 │ 12
    _HDR, _COMPOSER, _PAD = 28, 38, 18

    def _open_h(self) -> float:
        if self._open_target <= 0:
            self._open_target = self._compute_open_h()
        return self._open_target

    def _reply_font(self) -> QFont:
        return _font(14, QFont.Weight.Normal)

    def _body_need(self) -> float:
        w = OPEN_W - 2 * self._PAD
        if self._view == "activity":
            n = min(4, len(self._tasks))
            return 54.0 if n == 0 else n * 40.0 - 6
        if self.state == "approval":
            return 120.0
        if not (self._you or self._reply):
            return 30.0
        h = 0.0
        if self._you:
            h += 34
        if self._reply:
            fm = QFontMetrics(self._reply_font())
            h += fm.boundingRect(QRect(0, 0, int(w), 100000),
                                 int(Qt.TextFlag.TextWordWrap), self._reply).height() + 2
        return h

    def _compute_open_h(self) -> float:
        body = max(OPEN_BODY_MIN, min(OPEN_BODY_MAX, self._body_need()))
        tasks = 42 if (self._view == "chat" and self._tasks) else 0
        return (self._top_inset() + 10 + self._HDR + 12 + body + tasks
                + 10 + self._COMPOSER + 12)

    def _schedule_measure(self):
        self._measure_t.start()

    def _remeasure(self):
        new = self._compute_open_h()
        cur = self._open_target
        line = QFontMetrics(self._reply_font()).lineSpacing()
        if cur > 0 and abs(new - cur) < line * 0.9:
            return                           # sub-line change: don't move the panel
        self._open_target = new
        if self.hover.is_open:
            self._h.k = 240.0                # soft, no overshoot for content resizes
            self._h.set(new, 1.0)
            self._update_mask()
            self._kick()

    # ── glow appearance (live-reloadable from Appearance settings) ─────────
    def reload_glow(self, preview: bool = True):
        self._gcol, self._gk, self._gstyle = _glow_config()
        if preview:
            self._preview_until = time.monotonic() + 1.6
            self._kick()

    def _running_count(self) -> int:
        return sum(1 for t in self._tasks.values() if t.get("status") == "running")

    # ── public API, Qt thread ──────────────────────────────────────────────

    def set_state(self, state: str):
        """LISTENING from the runtime means "microphone open", not "user is
        speaking" — that is decided only by real speech energy (set_level)."""
        s = (state or "").upper()
        prev = self._conv
        self._conv_at = time.monotonic()
        if s in ("OFFLINE", "DISCONNECTED", "CONNECTING", "RECONNECTING"):
            self._offline, self._conv = True, None
        elif s == "THINKING":
            self._offline, self._conv = False, "thinking"
        elif s == "SPEAKING":
            self._offline, self._conv = False, "speaking"
        elif s == "LISTENING":
            self._offline = False
            recent = time.monotonic() - self._voice_at < VOICE_RELEASE_S
            self._conv = "listening" if recent else None
        elif s in ("SLEEPING", "IDLE", "MUTED"):
            self._offline, self._conv = False, None
        else:
            return
        if prev == "speaking" and self._conv != "speaking":
            # response finished: hold the visuals briefly, then rest
            QTimer.singleShot(int(RESPONSE_HOLD_S * 1000) + 50, self._expire_text)
        self._apply_state()

    def _expire_text(self):
        if self._conv is None and not self.hover.is_open:
            self._line = ""
        self._kick()

    def set_level(self, level: float):
        try:
            lv = max(0.0, min(1.0, float(level)))
        except Exception:
            return
        now = time.monotonic()
        self._level, self._level_at = lv, now
        if self._conv == "speaking":
            self._kick()
            return                         # playback level, not the user
        # adaptive noise floor: room hum must not read as "listening"
        if lv < self._floor * 1.6 + 0.02:
            self._floor = self._floor * 0.97 + lv * 0.03
        if lv > max(0.08, self._floor * 2.4 + 0.05) and not self._muted:
            self._voice_at = now
            if self._conv is None:
                self._conv = "listening"
                self._apply_state()
        self._kick()

    def set_mic(self, available: bool):
        self._mic_ok = bool(available)
        self.update()

    def set_muted(self, muted: bool):
        self._muted = bool(muted)
        self.update()

    def set_name(self, name: str):
        self._name_lc = (name or "thozha").strip().lower()

    def on_log(self, text: str):
        head, sep, rest = (text or "").partition(":")
        if not sep:
            return
        h, rest = head.strip().lower(), rest.strip()
        if h == "you":
            self._you = self._line = rest
            self._reply = ""
        elif h in ("thozha", "jarvis", self._name_lc):
            self._reply = self._line = rest
        else:
            return
        self._follow = True
        self._schedule_measure()
        self.update()

    def live_transcript(self, who: str, text: str):
        if not text:
            return
        self._line = text
        if who == "you":
            self._you = text
        else:
            self._reply = text
        self._schedule_measure()
        self.update()

    def on_task_event(self, task_id: str, status: str, title: str, stage: str):
        if not task_id:
            return
        status = (status or "").lower()
        if status in ("done", "completed", "failed", "cancelled"):
            t = self._tasks.pop(task_id, {"title": title})
            label = t.get("title") or title or "Task"
            ok = status in ("done", "completed")
            verb = "Finished" if ok else {"failed": "Failed"}.get(status, "Cancelled")
            self._line = f"{verb} · {label}"
            self._done_ok = ok
            self._done_until = time.monotonic() + 3.5
            self._flash = 1.0 if ok else 0.6
            QTimer.singleShot(3600, self._apply_state)
        else:
            row = self._tasks.setdefault(task_id, {})
            row["title"] = title or row.get("title") or "Task"
            row["stage"] = stage or row.get("stage") or ""
            # running / queued / waiting are kept distinct: only "running"
            # counts as an active agent.
            row["status"] = {"queued": "queued", "pending": "queued", "waiting": "waiting",
                             "blocked": "waiting", "paused": "waiting"}.get(status, "running")
            row["t0"] = row.get("t0") or time.monotonic()
        if self.hover.is_open:
            self.update()                  # never reshape an open panel
            if not self._timer.isActive():
                self._kick()
            self.state = display_state(
                approval=self._approval, conversation=self._conv,
                done=time.monotonic() < self._done_until,
                tasks=self._running_count(), offline=self._offline)
            return
        self._apply_state()

    def show_approval(self, title: str, detail: str):
        self._approval = True
        self._line = title
        self._approval_detail = detail or ""
        self._apply_state()

    def hide_approval(self):
        self._approval = False
        self._apply_state()

    # ── state resolution ──────────────────────────────────────────────────

    def _running(self) -> bool:
        return bool(self._tasks)

    def _apply_state(self):
        self.state = display_state(
            approval=self._approval, conversation=self._conv,
            done=time.monotonic() < self._done_until,
            tasks=self._running_count(), offline=self._offline)
        self._retarget()

    def _retarget(self):
        """Set spring targets.  Choreography: when opening, the shape leads
        and content fades in once there is room; when closing, content fades
        first and the shape only contracts once it is mostly gone."""
        opening = self.hover.is_open
        if opening:
            self._open_drawn = True
            self._open_target = self._compute_open_h()
            for s in (self._w, self._h, self._rad):
                s.k = 300.0
            self._w.set(OPEN_W, 0.80)          # tiny overshoot on expand only
            self._h.set(self._open_h(), 0.86)
            self._rad.set(30.0, 0.9)
            self._compact.set(0.0)
            # content target is gated in _tick by actual shape size
        else:
            self._content.set(0.0)
            if self._content.value > 0.25 and self._open_drawn:
                pass                           # shape waits; _tick re-calls
            else:
                self._open_drawn = False
                for s in (self._w, self._h, self._rad):
                    s.k = 420.0
                w, h = self._compact_size()
                self._w.set(w, 1.0)
                self._h.set(h, 1.0)
                rowless = self.state in ("collapsed", "listening", "speaking", "thinking", "working")
                self._rad.set(10.0 if rowless else 16.0, 1.0)
                self._compact.set(0.0 if rowless else 1.0)
        if self._reduce:
            for s in (self._w, self._h, self._rad, self._compact):
                s.snap()
            self._content.snap(1.0 if opening else 0.0)
        self._update_mask()
        self._sync_input()
        self._kick()

    def _compact_size(self):
        """Voice states do NOT grow the island — the surface glows instead.
        Only states with something to read get a compact row."""
        rw, rh = self._rest_size()
        if self.state in ("collapsed", "listening", "speaking", "thinking"):
            return rw, rh                # geometry never changes for voice/proximity
        if self.state == "working":
            return rw + 64, rh           # only while agents genuinely run
        w = COMPACT_W.get(self.state, 300)
        return max(w, rw + 40), rh + (34 if self.state != "approval" else 54)

    # ── pointer / hover ───────────────────────────────────────────────────

    def _poll_pointer(self):
        try:
            p = self.mapFromGlobal(QCursor.pos())
        except Exception:
            return
        pt = QPointF(p)
        region = self._open_region() if self.hover.is_open else self._rest_region()
        inside = region.contains(pt)
        # proximity (resting only): distance to the notch, 0 beyond 70 pt
        rr = self._rest_region()
        dx = max(rr.left() - pt.x(), 0.0, pt.x() - rr.right())
        dy = max(pt.y() - rr.bottom(), 0.0)
        near = max(0.0, 1.0 - math.hypot(dx, dy) / 70.0) if not inside else 1.0
        was_open = self.hover.is_open
        focused = self._input.hasFocus() and bool(self._input.text())
        now_open = self.hover.update(time.monotonic(), inside, focused)
        changed = now_open != was_open
        if abs(near - self._near) > 0.04 and not now_open:
            self._near = near
            changed = True
        if self.hover.state == "closing" or self._content.value > 0.25 and not now_open:
            changed = True
        if changed:
            self._retarget()

    def enterEvent(self, e):
        self._poll_pointer()
        super().enterEvent(e)

    def mousePressEvent(self, e):
        p = e.position()
        if self.hover.is_open and self._content.value > 0.5:
            for seg in ("seg_chat", "seg_act"):
                if self._btn_rect(seg).contains(p):
                    self._view = "chat" if seg == "seg_chat" else "activity"
                    self._remeasure()
                    self.update()
                    return
            for name in ("workspace", "pin", "stop", "mic"):
                if name == "stop" and not self._show_stop():
                    continue
                if self._btn_rect(name).contains(p):
                    self._press(name)
                    return
            for tid, r in self._task_rects():
                if r.contains(p):
                    self.open_task.emit(tid)
                    self.open_workspace.emit()
                    return
            if self._composer_rect().contains(p):
                self._focus_input()
            return
        self.hover.click(True)            # click on the rest/compact shape pins
        self._retarget()

    def _press(self, name: str):
        if name == "workspace":
            self.open_workspace.emit()
            self.hover.escape()
            self._retarget()
        elif name == "pin":
            self.hover.click(True)
            self.update()
        elif name == "stop":
            self.request_interrupt.emit()
        elif name == "mic":
            self.request_mute.emit()

    def wheelEvent(self, e):
        if self.hover.is_open and self._view == "chat" and self._body_rect().contains(e.position()):
            dy = e.pixelDelta().y() or e.angleDelta().y() / 3
            self._scroll -= dy
            self._follow = False
            body = self._body_rect()
            fm = QFontMetrics(self._reply_font())
            rh = fm.boundingRect(QRect(0, 0, int(body.width()), 100000),
                                 int(Qt.TextFlag.TextWordWrap), self._reply).height() if self._reply else 0
            max_scroll = max(0.0, (34 if self._you else 0) + rh + 2 - body.height())
            if self._scroll >= max_scroll - 2:
                self._follow = True      # back at the bottom: follow new text again
            self.update()
            e.accept()
            return
        super().wheelEvent(e)

    def keyPressEvent(self, e):
        if e.key() == Qt.Key.Key_Escape:
            self.collapse()
            return
        super().keyPressEvent(e)

    def collapse(self):
        self.hover.escape()
        self._input.clearFocus()
        self._retarget()

    def pin(self):
        """Summon (shortcut / menu bar): open and pin with the composer focused."""
        if not self.hover.pinned:
            self.hover.click(True)
        self._ensure_present()
        self._retarget()
        QTimer.singleShot(0 if self._reduce else 180, self._focus_input)

    def _focus_input(self):
        if not self.hover.is_open:
            return
        self._sync_input(force=True)
        self.raise_()
        self.activateWindow()
        self._input.setFocus()

    def _send_input(self):
        text = self._input.text().strip()
        if not text:
            return
        self._input.clear()
        self._you = self._line = text
        self.submit_text.emit(text)
        self.update()

    # ── animation loop ─────────────────────────────────────────────────────

    def _kick(self):
        if not self._timer.isActive():
            self._last = time.monotonic()
            self._timer.start()

    def _tick(self):
        now = time.monotonic()
        dt = min(0.064, max(0.0, now - self._last))
        self._last = now
        if dt > 0:
            self.frame_times.append(dt)
            if len(self.frame_times) > 600:
                del self.frame_times[:300]

        # content gating: appear once the shape has ~70% of its open size
        if self.hover.is_open:
            frac = (self._h.value - self._rest_size()[1]) / max(1.0, self._open_h() - self._rest_size()[1])
            self._content.set(1.0 if frac > 0.55 else 0.0)
        elif self._open_drawn and self._content.value <= 0.25:
            self._retarget()                  # content gone: now contract

        moving = False
        for s in (self._w, self._h, self._rad, self._content, self._compact):
            moving |= s.step(dt)

        if now - self._level_at > 0.25:
            self._level *= math.exp(-dt * 8)
        if self._conv == "listening" and now - self._voice_at > VOICE_RELEASE_S:
            self._conv = None             # silence: visually release, mic stays open
            self._apply_state()
        if self._conv == "thinking" and now - self._conv_at > THINKING_STALE_S:
            self._conv = None             # no provider event for 45 s: not "thinking"
            self._apply_state()
        # whole-surface illumination from REAL amplitude, smooth attack/release
        if self.state in ("listening", "speaking"):
            # identical mapping for mic (you) and playback (Thozha): pure amplitude
            tgt = min(1.0, self._level * 1.9)
        elif self.state == "thinking":
            # gentle breathing of the same diffused light, no moving dot
            tgt = 0.12 + (0.0 if self._reduce else 0.08 * math.sin(now * 2.2))
        else:
            tgt = 0.0
        if now < self._preview_until:
            tgt = max(tgt, 0.75)             # settings preview pulse
        tgt = max(tgt, self._flash)
        self._flash *= math.exp(-dt * 1.6)
        if self._flash < 0.02:
            self._flash = 0.0
        rate = 14.0 if tgt > self._glow else 3.2
        self._glow += (tgt - self._glow) * min(1.0, dt * rate)
        if self._glow < 0.004 and tgt == 0:
            self._glow = 0.0
        audio = self.state in ("listening", "speaking")
        for i in range(_BAR_COUNT):
            centre = 1.0 - abs(i - (_BAR_COUNT - 1) / 2) / (_BAR_COUNT / 2)
            tgt = self._level * (0.3 + 0.7 * centre) if audio else 0.0
            self._bars[i] += (tgt - self._bars[i]) * min(1.0, dt * 18)
        phase = (self.state == "thinking" or (self._tasks and (
            self.state == "working" or self._content.value > 0.01))) and not self._reduce
        if phase:
            self._phase = (self._phase + dt * 1.3) % 1.0

        self._sync_input()
        self.update()
        if self.state == "thinking" and not self._reduce:
            phase = True
        if not (moving or phase or self._level > 0.01 or self._glow > 0.0
                or now < self._preview_until
                or self._flash > 0.0 or self._conv == "listening"
                or any(b > 0.01 for b in self._bars)):
            self._timer.stop()                # idle: no redraws at all
            self._update_mask()

    def _update_mask(self):
        # Mask = union of current and target shape (stable while animating, so
        # no per-frame WindowServer reshapes) — everything else clicks through.
        cur = self._rect_for(self._w.value, self._h.value)
        tgt = self._rect_for(self._w.target, self._h.target)
        pad = 10                              # contour glow reaches <= 6px
        r = cur.united(tgt).adjusted(-pad, 0, pad, pad).toRect()
        self.setMask(QRegion(r))

    def _sync_input(self, force: bool = False):
        show = self.hover.is_open and (self._content.value > 0.6 or force)
        if show:
            r = self._composer_rect()
            right = 5 + 28 + (32 if self._show_stop() else 0) + 8
            self._input.setGeometry(int(r.left() + 16), int(r.top() + 6),
                                    int(r.width() - 16 - right), int(r.height() - 12))
            if not self._input.isVisible():
                self._input.show()
        elif self._input.isVisible():
            self._input.hide()

    def _shape_rect(self) -> QRectF:
        return self._rect_for(self._w.value, self._h.value)

    def _panel(self) -> QRectF:
        return self._rect_for(OPEN_W, self._open_h())

    # ── layout (canvas coords; laid out against the FINAL open rect so text
    #    never reflows while the shape animates — clipping reveals it) ──────

    def _seg_track(self) -> QRectF:
        r = self._panel()
        top = self._top_inset() + 10
        return QRectF(r.left() + self._PAD, top + 2, 148, 24)

    def _btn_rect(self, which: str) -> QRectF:
        r = self._panel()
        top = self._top_inset() + 10
        if which in ("seg_chat", "seg_act"):
            t = self._seg_track().adjusted(2, 2, -2, -2)
            half = t.width() / 2
            return QRectF(t.left() + (0 if which == "seg_chat" else half), t.top(), half, t.height())
        if which in ("pin", "workspace"):
            idx = {"workspace": 0, "pin": 1}[which]
            return QRectF(r.right() - self._PAD - 26 * (idx + 1) - 4 * idx, top + 1, 26, 26)
        c = self._composer_rect()
        if which == "mic":
            return QRectF(c.right() - 5 - 28, c.top() + 5, 28, 28)
        return QRectF(c.right() - 5 - 28 - 4 - 28, c.top() + 5, 28, 28)   # stop

    def _composer_rect(self) -> QRectF:
        r = self._panel()
        return QRectF(r.left() + 14, r.bottom() - 12 - self._COMPOSER,
                      r.width() - 28, self._COMPOSER)

    def _body_rect(self) -> QRectF:
        r = self._panel()
        top = self._top_inset() + 10 + self._HDR + 12
        bottom = self._composer_rect().top() - 10 - (42 if (self._view == "chat" and self._tasks) else 0)
        return QRectF(r.left() + self._PAD, top, r.width() - 2 * self._PAD, max(0.0, bottom - top))

    def _task_rects(self):
        r = self._panel()
        c = self._composer_rect()
        out = []
        if self._view == "activity":
            ids = list(self._tasks)[:4]
            top = self._body_rect().top()
            return [(tid, QRectF(r.left() + 14, top + 40 * i, r.width() - 28, 34))
                    for i, tid in enumerate(ids)]
        for tid in list(self._tasks)[:1]:
            out.append((tid, QRectF(r.left() + 14, c.top() - 10 - 34, r.width() - 28, 34)))
        return out

    def _show_stop(self) -> bool:
        return self.state in ("speaking", "thinking") or bool(self._tasks)

    def mouseMoveEvent(self, e):
        self._hot_pt = e.position()
        self.update()
        super().mouseMoveEvent(e)

    def leaveEvent(self, e):
        self._hot_pt = None
        self.update()
        super().leaveEvent(e)

    def _hot(self, r: QRectF) -> bool:
        pt = getattr(self, "_hot_pt", None)
        return pt is not None and r.contains(pt)

    # ── shape: one continuous surface grown out of the camera housing ─────

    def _shape_path(self, r: QRectF, rad: float) -> QPainterPath:
        path = QPainterPath()
        rad = min(rad, r.height() / 2, r.width() / 2)
        if not self._notch:
            path.addRoundedRect(r, rad, rad)
            return path
        # Shoulder fillet grows with the surface so the expansion reads as the
        # bezel flowing outward, not a box hung under the notch.
        rest_h = self._rest_size()[1]
        grow = max(0.0, min(1.0, (r.height() - rest_h) / 80.0))
        f = 14.0 * grow             # zero at rest: exactly the notch
        if f < 0.5:
            path.addRoundedRect(QRectF(r.left(), -rad, r.width(), r.height() + rad), rad, rad)
            return path
        k = 0.5523                     # cubic circle constant → continuous corners
        L, R, B = r.left(), r.right(), r.bottom()
        path.moveTo(L - f, 0)
        path.cubicTo(L - f + f * k, 0, L, f - f * k, L, f)
        path.lineTo(L, B - rad)
        path.cubicTo(L, B - rad + rad * k * 1.1, L + rad - rad * k * 1.1, B, L + rad, B)
        path.lineTo(R - rad, B)
        path.cubicTo(R - rad + rad * k * 1.1, B, R, B - rad + rad * k * 1.1, R, B - rad)
        path.lineTo(R, f)
        path.cubicTo(R, f - f * k, R + f - f * k, 0, R + f, 0)
        path.closeSubpath()
        return path

    def _paint_shadow(self, p: QPainter, r: QRectF, amount: float):
        """Shadow emerges with the expansion (stacked translucent rounded
        rects — cheap, no blur pass)."""
        if amount <= 0.01:
            return
        p.setPen(Qt.PenStyle.NoPen)
        for i in range(5, 0, -1):
            a = amount * 0.05 * (6 - i) / 5
            p.setBrush(QColor(0, 0, 0, int(255 * a)))
            g = r.adjusted(-i * 1.2, 0, i * 1.2, i * 2.0)
            p.drawRoundedRect(g, self._rad.value + i * 2, self._rad.value + i * 2)

    def paintEvent(self, _e):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        p.setRenderHint(QPainter.RenderHint.TextAntialiasing)
        r = self._shape_rect()
        if r.width() < 2:
            return
        rest_h = self._rest_size()[1]
        grow = max(0.0, min(1.0, (r.height() - rest_h) / max(1.0, self._open_h() - rest_h)))
        # external drop shadow removed: it read as dark spill under the notch
        path = self._shape_path(r, self._rad.value)
        p.fillPath(path, QColor(0, 0, 0, 255))
        # No outline or stroke at any time.  The black surface must remain
        # visually black; only the glow (when active) is drawn around it.

        self._paint_glow(p, path, r)
        p.setClipPath(path)
        top = self._top_inset()
        if self._compact.value > 0.01:
            p.setOpacity(self._compact.value)
            self._paint_compact(p, QRectF(r.left() + 16, top + 4,
                                          r.width() - 32, r.bottom() - top - 8))
        if self._content.value > 0.01:
            p.setOpacity(self._content.value)
            # content rises 6px and settles from 0.98 scale as it appears
            s = 0.98 + 0.02 * self._content.value
            p.translate(self.CANVAS_W / 2, top + 6 * (1 - self._content.value))
            p.scale(s, s)
            p.translate(-self.CANVAS_W / 2, -top)
            self._paint_open(p)
            p.resetTransform()
        p.setOpacity(1.0)
        if self._compact.value < 0.5 and self._content.value < 0.5:
            self._paint_rest(p, r)
        p.end()

    def _paint_glow(self, p: QPainter, path: QPainterPath, r: QRectF):
        """Contour light driven by REAL mic/playback amplitude (see
        paint_contour_glow).  Idle: nothing is drawn."""
        if self._gcol is None or self._glow <= 0.002:
            return
        paint_contour_glow(p, path, QRectF(self.rect()), self._glow,
                           self._gstyle, self._gcol, self._gk)

    # ── identity: the Thozha "seed" ───────────────────────────────────────

    def _paint_seed(self, p: QPainter, c: QPointF, size: float = 1.0):
        """Thozha's mark: an amber core in a ring.  The ring is honest — it
        swells only with real mic/playback amplitude, sweeps only while the
        model is actually thinking or a task is actually running."""
        lv = max(self._bars) if self._bars else 0.0
        core = 4.2 * size
        ring = (8.5 + 3.5 * lv) * size
        p.setPen(Qt.PenStyle.NoPen)
        lv = max(lv, self._glow * 0.6)
        ring = (8.5 + 3.5 * lv) * size
        halo = QColor(ACCENT)
        halo.setAlphaF(0.04 + 0.22 * lv)
        p.setBrush(halo)
        p.drawEllipse(c, ring + 2.5 * size, ring + 2.5 * size)
        from PyQt6.QtGui import QPen
        pen = QPen(QColor(ACCENT.red(), ACCENT.green(), ACCENT.blue(), 150), 1.4 * size)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        p.setPen(pen)
        p.setBrush(Qt.BrushStyle.NoBrush)
        box = QRectF(c.x() - ring, c.y() - ring, 2 * ring, 2 * ring)
        if self.state in ("thinking", "working") and not self._reduce:
            start = int(-self._phase * 360 * 16)
            p.drawArc(box, start, 100 * 16)
            pen.setColor(QColor(ACCENT.red(), ACCENT.green(), ACCENT.blue(), 50))
            p.setPen(pen)
            p.drawArc(box, start + 100 * 16, 260 * 16)
        else:
            p.drawEllipse(box)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(ERR if (self._offline or self._muted or not self._mic_ok) else ACCENT)
        p.drawEllipse(c, core, core)

    def _status_colour(self) -> QColor:
        if self._offline:
            return QColor(255, 196, 92)   # reconnecting: amber, not alarm red
        if not self._mic_ok or self._muted:
            return ERR
        return {"listening": PEARL, "speaking": PEARL, "thinking": TEXT_2,
                "working": ACCENT, "approval": QColor(255, 196, 92),
                "done": OK if self._done_ok else ERR}.get(self.state, QColor(255, 255, 255, 70))

    def _paint_rest(self, p: QPainter, r: QRectF):
        """Resting: absolutely nothing drawn.  The physical notch remains
        pitch-black and visually identical to macOS's own camera housing.
        Background agents are indicated only when the island expands."""
        pass

    def _paint_bars(self, p: QPainter, rect: QRectF, colour: QColor):
        p.setPen(Qt.PenStyle.NoPen)
        n = len(self._bars)
        bw = 3.0
        gap = (rect.width() - n * bw) / max(1, n - 1)
        for i, b in enumerate(self._bars):
            h = max(2.0, b * rect.height())
            c = QColor(colour)
            c.setAlphaF(0.35 + 0.65 * min(1.0, b * 2.2))
            p.setBrush(c)
            p.drawRoundedRect(QRectF(rect.left() + i * (bw + gap),
                                     rect.center().y() - h / 2, bw, h), 1.5, 1.5)

    def _paint_compact(self, p: QPainter, r: QRectF):
        h = r.height() if self.state != "approval" else 30
        right_w = 0.0
        if self._tasks and self.state != "working":
            right_w = 26
            p.setFont(_font(11, QFont.Weight.DemiBold))
            p.setPen(ACCENT)
            p.drawText(QRectF(r.right() - right_w, r.top(), right_w, h),
                       Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignRight,
                       f"{len(self._tasks)}")
        tr = QRectF(r.left() + 14, r.top(), r.width() - 14 - right_w - 10, h)
        p.setFont(_font(12.5, QFont.Weight.Medium))
        p.setPen(TEXT)
        fm = QFontMetrics(p.font())
        text = self._row_text()
        mode = Qt.TextElideMode.ElideLeft if self.state in ("listening", "speaking") \
            else Qt.TextElideMode.ElideRight
        p.drawText(tr, Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft,
                   fm.elidedText(text, mode, int(tr.width())))
        if self.state == "approval":
            p.setFont(_font(11, QFont.Weight.Normal))
            p.setPen(TEXT_2)
            p.drawText(QRectF(tr.left(), r.top() + 28, r.width() - 40, 18),
                       Qt.AlignmentFlag.AlignLeft, "Hover to review · nothing approved yet")

    @staticmethod
    def _elapsed(t0: float) -> str:
        s = int(time.monotonic() - t0)
        return f"{s // 60}m {s % 60:02d}s" if s >= 60 else f"{s}s"

    def _row_text(self) -> str:
        if not self._mic_ok and self.state == "listening":
            return "Microphone unavailable"
        if self.state == "listening":
            return self._you or "Listening…"
        if self.state == "thinking":
            return "Thinking…"
        if self.state == "speaking":
            return self._reply or "Speaking"
        if self.state == "working":
            if not self._tasks:
                return "Working"
            first = next(iter(self._tasks.values()))
            more = f"  ·  +{len(self._tasks) - 1}" if len(self._tasks) > 1 else ""
            return f"{first.get('title', 'Task')}  ·  {first.get('stage', '')}{more}"
        if self.state == "offline":
            return "Reconnecting…"
        return self._line

    def _header_status(self) -> str:
        if self._offline:
            return "Reconnecting"
        if self._muted:
            return "Microphone muted"
        if not self._mic_ok:
            return "Microphone unavailable"
        base = {"listening": "Hearing you", "thinking": "Thinking",
                "speaking": "Speaking", "working": "Working in the background",
                "approval": "Needs your decision", "done": "Done"}.get(self.state, "Ready")
        return base

    def _paint_icon_btn(self, p: QPainter, r: QRectF, kind: str, active=False):
        from PyQt6.QtGui import QPen
        hot = self._hot(r)
        p.setPen(Qt.PenStyle.NoPen)
        if active:
            p.setBrush(QColor(255, 255, 255, 36))
        elif hot:
            p.setBrush(FILL_HI)
        else:
            p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawEllipse(r)
        c = r.center()
        col = ACCENT if active else (TEXT if hot else TEXT_2)
        if kind == "mic" and (self._muted or not self._mic_ok):
            col = ERR
        pen = QPen(col, 1.5)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        p.setBrush(Qt.BrushStyle.NoBrush)
        if kind == "workspace":          # two offset rounded squares = "open window"
            p.drawRoundedRect(QRectF(c.x() - 5.5, c.y() - 3.5, 9, 9), 2.2, 2.2)
            p.drawLine(QPointF(c.x() - 2, c.y() - 6), QPointF(c.x() + 5.5, c.y() - 6))
            p.drawLine(QPointF(c.x() + 5.5, c.y() - 6), QPointF(c.x() + 5.5, c.y() + 1.5))
        elif kind == "pin":
            if active:
                p.setBrush(col)
            path = QPainterPath()
            path.moveTo(c.x(), c.y() + 6.5)
            path.lineTo(c.x(), c.y() + 1.5)
            p.drawPath(path)
            p.drawEllipse(QPointF(c.x(), c.y() - 2.2), 3.6, 3.6)
        elif kind == "stop":
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(col)
            p.drawRoundedRect(QRectF(c.x() - 4, c.y() - 4, 8, 8), 2, 2)
        elif kind == "mic":
            p.drawRoundedRect(QRectF(c.x() - 3, c.y() - 7, 6, 10), 3, 3)
            p.drawArc(QRectF(c.x() - 5.5, c.y() - 4, 11, 9), 180 * 16, 180 * 16)
            p.drawLine(QPointF(c.x(), c.y() + 5), QPointF(c.x(), c.y() + 7))
            if self._muted or not self._mic_ok:
                p.drawLine(QPointF(c.x() - 6, c.y() - 7), QPointF(c.x() + 6, c.y() + 7))

    def _paint_open(self, p: QPainter):
        """Compact composition: [Chat|Activity] ·········· pin  workspace
        body (content-sized, scrolls) · optional task row · pill composer.
        No brand mark and no permanent status text: status only appears
        when it is information (muted, reconnecting, waiting for you)."""
        r = self._panel()
        top = self._top_inset() + 10
        # segmented control: one quiet track, selected thumb
        track = self._seg_track()
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(255, 255, 255, 16))
        p.drawRoundedRect(track, 12, 12)
        n_run = self._running_count()
        for seg, label in (("seg_chat", "Chat"), ("seg_act", "Activity")):
            sr = self._btn_rect(seg)
            sel = (self._view == "chat") == (seg == "seg_chat")
            if sel:
                p.setBrush(QColor(255, 255, 255, 40))
                p.drawRoundedRect(sr, 10, 10)
            p.setFont(_font(11.5, QFont.Weight.DemiBold if sel else QFont.Weight.Medium))
            p.setPen(TEXT if sel else (TEXT_2 if self._hot(sr) else TEXT_3))
            txt = label + (f"  {n_run}" if seg == "seg_act" and n_run else "")
            p.drawText(sr, Qt.AlignmentFlag.AlignCenter, txt)
            p.setPen(Qt.PenStyle.NoPen)
        # status only when it means something
        status = None
        if self._offline:
            status = ("Reconnecting", ERR)
        elif self._muted:
            status = ("Mic muted", ERR)
        elif not self._mic_ok:
            status = ("No microphone", ERR)
        elif self.state == "approval":
            status = ("Waiting for you", ACCENT)
        if status:
            p.setFont(_font(11, QFont.Weight.Medium))
            p.setPen(status[1])
            p.drawText(QRectF(track.right() + 12, track.top(), 160, track.height()),
                       Qt.AlignmentFlag.AlignVCenter, status[0])
        if self._hot(QRectF(r.left(), r.top(), r.width(), top + 34)) or self.hover.pinned:
            self._paint_icon_btn(p, self._btn_rect("pin"), "pin", self.hover.pinned)
            self._paint_icon_btn(p, self._btn_rect("workspace"), "workspace")

        body = self._body_rect()
        tasks = self._task_rects()
        y = body.top()
        p.save()
        p.setClipRect(body.adjusted(0, -2, 0, 2))
        if self._view == "activity":
            if not self._tasks:
                p.setFont(_font(13, QFont.Weight.Medium))
                p.setPen(TEXT_2)
                p.drawText(QRectF(body.left(), y + 2, body.width(), 20), 0, "Nothing running")
                p.setFont(_font(11.5, QFont.Weight.Normal))
                p.setPen(TEXT_3)
                p.drawText(QRectF(body.left(), y + 24, body.width(), 30), Qt.TextFlag.TextWordWrap,
                           "Agents appear here only while they actually run.")
        elif self.state == "approval":
            p.setFont(_font(14, QFont.Weight.Medium))
            p.setPen(TEXT)
            p.drawText(QRectF(body.left(), y, body.width(), 40),
                       Qt.TextFlag.TextWordWrap, self._line[:140])
            p.setFont(_font(12, QFont.Weight.Normal))
            p.setPen(TEXT_2)
            p.drawText(QRectF(body.left(), y + 44, body.width(), body.bottom() - y - 44),
                       Qt.TextFlag.TextWordWrap,
                       (self._approval_detail[:260] + "\nDecide in the Thozha window — "
                        "nothing has been approved."))
        elif not (self._you or self._reply):
            p.setFont(_font(15, QFont.Weight.Medium))
            p.setPen(TEXT_2)
            p.drawText(QRectF(body.left(), y + 4, body.width(), 22), 0, "Ask me anything.")
        else:
            flags = int(Qt.TextFlag.TextWordWrap)
            rf = self._reply_font()
            fm = QFontMetrics(rf)
            reply_h = (fm.boundingRect(QRect(0, 0, int(body.width()), 100000), flags,
                                       self._reply).height() + 2) if self._reply else 0
            content_h = (34 if self._you else 0) + reply_h
            max_scroll = max(0.0, content_h - body.height())
            if self._follow:
                self._scroll = max_scroll
            self._scroll = max(0.0, min(max_scroll, self._scroll))
            y = body.top() - self._scroll
            if self._you:
                p.setFont(_font(12.5, QFont.Weight.Normal))
                fy = QFontMetrics(p.font())
                txt = fy.elidedText(self._you, Qt.TextElideMode.ElideLeft, int(body.width() * 0.78))
                bw = fy.horizontalAdvance(txt) + 22
                br = QRectF(body.right() - bw, y, bw, 24)
                p.setPen(Qt.PenStyle.NoPen)
                p.setBrush(QColor(255, 255, 255, 24))
                p.drawRoundedRect(br, 12, 12)
                p.setPen(TEXT)
                p.drawText(br, Qt.AlignmentFlag.AlignCenter, txt)
                y += 34
            if self._reply:
                p.setFont(rf)
                p.setPen(TEXT)
                p.drawText(QRectF(body.left(), y, body.width(), reply_h + 4), flags, self._reply)
            p.restore()
            p.save()
            # soft fade where text scrolls under the edges (no borders)
            for edge, show in ((body.top(), self._scroll > 1), (body.bottom(), self._scroll < max_scroll - 1)):
                if show:
                    g = QLinearGradient(0, edge, 0, edge + (14 if edge == body.top() else -14))
                    g.setColorAt(0, QColor(0, 0, 0, 255))
                    g.setColorAt(1, QColor(0, 0, 0, 0))
                    p.fillRect(QRectF(body.left(), min(edge, edge - 14) if edge != body.top() else edge,
                                      body.width(), 14), g)
        p.restore()

        # ── live activities: one quiet line per running task
        for tid, tr in tasks:
            t = self._tasks.get(tid, {})
            hot = self._hot(tr)
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(FILL_HI if hot else FILL)
            p.drawRoundedRect(tr, 10, 10)
            # indeterminate sweep — never a percentage
            from PyQt6.QtGui import QPen
            pen = QPen(ACCENT, 1.6)
            pen.setCapStyle(Qt.PenCapStyle.RoundCap)
            p.setPen(pen)
            box = QRectF(tr.left() + 11, tr.center().y() - 5.5, 11, 11)
            if self._reduce:
                p.drawEllipse(box)
            else:
                p.drawArc(box, int(-self._phase * 360 * 16), 110 * 16)
            st = t.get("status", "running")
            el = self._elapsed(t.get("t0", time.monotonic())) if st == "running" else st
            p.setFont(_font(12.5, QFont.Weight.Medium))
            p.setPen(TEXT)
            fm = QFontMetrics(p.font())
            title = t.get("title", "Task")
            tw = min(fm.horizontalAdvance(title) + 6, int(tr.width() * 0.55))
            p.drawText(QRectF(tr.left() + 32, tr.top(), tw, tr.height()),
                       Qt.AlignmentFlag.AlignVCenter,
                       fm.elidedText(title, Qt.TextElideMode.ElideRight, tw))
            p.setFont(_font(12, QFont.Weight.Normal))
            p.setPen(TEXT_2)
            fm2 = QFontMetrics(p.font())
            sx = tr.left() + 32 + tw + 10
            sw = int(tr.right() - 58 - sx)
            p.drawText(QRectF(sx, tr.top(), sw, tr.height()), Qt.AlignmentFlag.AlignVCenter,
                       fm2.elidedText(t.get("stage", ""), Qt.TextElideMode.ElideRight, sw))
            p.setPen(TEXT_3)
            p.drawText(QRectF(tr.right() - 56, tr.top(), 44, tr.height()),
                       Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignRight, el)

        # ── composer
        c = self._composer_rect()
        focus = self._input.hasFocus()
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(255, 255, 255, 28 if focus else 18))
        p.drawRoundedRect(c, c.height() / 2, c.height() / 2)
        self._paint_icon_btn(p, self._btn_rect("mic"), "mic", self._conv == "listening")
        if self._show_stop():
            self._paint_icon_btn(p, self._btn_rect("stop"), "stop")
