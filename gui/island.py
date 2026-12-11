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
GLOW_STYLES = ("rim", "hairline", "lip")
GLOW_SPREAD_DEFAULT = 12.0     # logical points of light beyond the notch contour
GLOW_SOFTNESS_DEFAULT = 0.6    # 0 = tight falloff, 1 = very diffuse
_GLOW_BANDS = 12               # concentric bands; each is one stroke


def _glow_shape():
    """(spread in points, softness 0..1) from settings."""
    try:
        from memory.config_manager import load_api_keys
        c = load_api_keys() or {}
    except Exception:
        c = {}
    try:
        spread = float(c.get("island_glow_spread", GLOW_SPREAD_DEFAULT))
    except Exception:
        spread = GLOW_SPREAD_DEFAULT
    try:
        soft = float(c.get("island_glow_softness", GLOW_SOFTNESS_DEFAULT))
    except Exception:
        soft = GLOW_SOFTNESS_DEFAULT
    return max(4.0, min(24.0, spread)), max(0.0, min(1.0, soft))


def _colour_for(name):
    name = str(name or "pearl").lower()
    if name == "off":
        return None
    col = GLOW_COLOURS.get(name) or QColor(name)
    return col if col.isValid() else GLOW_COLOURS["pearl"]


def paint_contour_glow(p: QPainter, path: QPainterPath, canvas: QRectF, g: float,
                       style: str, col: QColor, k: float,
                       spread: float = GLOW_SPREAD_DEFAULT,
                       softness: float = GLOW_SOFTNESS_DEFAULT):
    """Diffused light hugging the notch contour, in displayable pixels only.

    Intensity I(x) falls from the contour (x = 0) to zero at `spread` points,
    with its falloff exponent set by `softness`.  It is realised as concentric
    strokes, outermost first; each stroke's alpha is chosen so the stacked
    result equals I at that distance (exact for "over" compositing).  Strokes
    are clipped to outside the black shape, so the notch is never lightened.
    The light is uniform along the whole contour: no hotspot, no frame."""
    if g <= 0.002 or col is None:
        return
    S = max(1.0, float(spread) * (0.35 if style == "hairline" else 1.0))
    pe = 0.6 + 2.2 * (1.0 - max(0.0, min(1.0, float(softness))))
    peak = min(0.9, 0.6 * g * k)
    if peak <= 0.002:
        return

    def intensity(x: float) -> float:
        return peak * (1.0 - x / S) ** pe if x < S else 0.0

    p.save()
    outside = QPainterPath()
    outside.addRect(canvas)
    clip = outside.subtracted(path)
    if style == "lip":
        b = path.boundingRect()
        keep = QPainterPath()
        keep.addRect(QRectF(canvas.left(), b.top() + b.height() * 0.55,
                            canvas.width(), canvas.height()))
        clip = clip.intersected(keep)
    p.setClipPath(clip)
    p.setBrush(Qt.BrushStyle.NoBrush)
    n = _GLOW_BANDS
    prev = 0.0
    for i in range(n):
        r_out = S * (n - i) / n
        r_in = S * (n - i - 1) / n
        cur = intensity(0.5 * (r_out + r_in))
        a = 1.0 - (1.0 - cur) / max(1e-6, 1.0 - prev)
        prev = cur
        if a <= 0.001:
            continue
        c = QColor(col)
        c.setAlphaF(max(0.0, min(1.0, a)))
        pen = QPen(c, 2.0 * r_out)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        p.drawPath(path)
    p.restore()


GLOW_COLOUR, GLOW_INTENSITY, GLOW_STYLE = _glow_config()
GLOW_SPREAD, GLOW_SOFTNESS = _glow_shape()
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
    cancel_task = pyqtSignal(str)      # user-confirmed cancel of a real task
    switch_conversation = pyqtSignal(str)
    new_conversation = pyqtSignal()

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
        self._view = "chat"                # chat | activity | task | agent | convos
        self._convos: list[dict] = []      # [{id,title,active}] supplied by the window
        self._conv_title = ""
        self._rows: dict[str, dict] = {}   # authoritative snapshot (all recent tasks)
        self._snap_seen = False
        self._detail_id = ""               # parent task being inspected
        self._agent_id = ""                # child agent being inspected
        self._sub = "events"               # agent view: events | result
        self._list_scroll = 0.0
        self._dot_a: dict[str, float] = {}  # per-agent presence for smooth arrival/exit
        self._action = ""                  # current real desktop action caption
        self._action_until = 0.0
        self._action_bad = False
        self._cancel_arm = ("", 0.0)
        self._glow = 0.0                   # whole-surface illumination 0..1
        self._gcol, self._gk, self._gstyle = GLOW_COLOUR, GLOW_INTENSITY, GLOW_STYLE
        self._gspread, self._gsoft = GLOW_SPREAD, GLOW_SOFTNESS
        self._norm_peak = 0.0              # running peak of the active audio source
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
        if self._view in ("task", "agent"):
            return 176.0
        if self._view == "convos":
            return 30.0 + 34.0 * min(5, len(self._convos))
        if self._view == "activity":
            n = min(4, len(self._parents()))
            return 54.0 if n == 0 else n * 38.0 - 4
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
        self._gspread, self._gsoft = _glow_shape()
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
                self._rad.set(10.0, 1.0)
                self._compact.set(1.0 if w > self._rest_size()[0] + 1 else 0.0)
        if self._reduce:
            for s in (self._w, self._h, self._rad, self._compact):
                s.snap()
            self._content.snap(1.0 if opening else 0.0)
        self._update_mask()
        self._sync_input()
        self._kick()

    def _wing_need(self) -> float:
        """Horizontal room (each side of the camera cutout) the current real
        activity needs.  Height never changes automatically."""
        now = time.monotonic()
        need = 0.0
        if self._approval:
            need = max(need, 84.0)
        if self._action and now < self._action_until:
            need = max(need, 140.0)
        if now < self._done_until:
            need = max(need, 150.0)
        if self._running_count():
            need = max(need, 30.0)
        if self._conv == "thinking":
            need = max(need, 46.0)
        if self._offline:
            need = max(need, 100.0)
        return need

    def _compact_size(self):
        rw, rh = self._rest_size()
        return rw + 2 * self._wing_need(), rh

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
            for name in ("convos", "workspace", "pin", "stop", "mic"):
                if name == "stop" and not self._show_stop():
                    continue
                if self._btn_rect(name).contains(p):
                    self._press(name)
                    return
            v = self._view
            body = self._body_rect()
            if v == "convos":
                for key, r in self._convo_rects():
                    if r.contains(p):
                        if key == "__new__":
                            self.new_conversation.emit()
                        else:
                            self.switch_conversation.emit(key)
                        self._view = "chat"
                        self._you = self._reply = self._line = ""
                        self._remeasure()
                        self.update()
                        return
                return
            if v == "chat":
                for tid, r in self._task_rects():
                    if r.contains(p):
                        self._open_detail(tid)
                        return
            elif v == "activity":
                if body.contains(p):
                    for tid, r in self._list_rects():
                        if r.contains(p):
                            self._open_detail(tid)
                            return
            else:
                if self._back_rect().contains(p):
                    self._go_back()
                    return
                row = self._inspected()
                if row and row["status"] in self._ACTIVE and self._cancel_rect().contains(p):
                    self._arm_cancel(row["id"])
                    return
                if v == "task" and body.contains(p):
                    for tid, r in self._list_rects():
                        if r.contains(p):
                            self._open_detail(tid)
                            return
                if v == "agent":
                    for which in ("events", "result"):
                        if self._sub_rect(which).contains(p):
                            self._sub = which
                            self.update()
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
        elif name == "convos":
            self._view = "chat" if self._view == "convos" else "convos"
            self._remeasure()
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
        if self.hover.is_open and self._view in ("activity", "task") \
                and self._body_rect().contains(e.position()):
            dy = e.pixelDelta().y() or e.angleDelta().y() / 3
            body = self._body_rect()
            avail = body.height() - (0 if self._view == "activity" else 48)
            mx = max(0.0, 38 * len(self._list_rows()) - 4 - avail)
            self._list_scroll = max(0.0, min(mx, self._list_scroll - dy))
            self.update()
            e.accept()
            return
        super().wheelEvent(e)

    def keyPressEvent(self, e):
        if e.key() == Qt.Key.Key_Escape:
            if self._view == "convos":
                self._view = "chat"
                self._remeasure()
                self.update()
                return
            if self._view in ("task", "agent"):
                self._go_back()
                return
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
        if self._conv in ("listening", "speaking"):
            # identical mapping for mic (you) and playback (Thozha): pure amplitude
            # Normalise per source: a quiet voice and a loud voice both fill the
            # expressive range. n = level relative to its own recent peak.
            self._norm_peak = max(self._level, self._norm_peak * math.exp(-dt * 0.35))
            n = self._level / max(0.12, self._norm_peak)
            amp = min(1.0, self._level * 2.2)
            tgt = min(1.0, (amp ** 0.8) * (0.6 + 0.4 * n))
        elif self._conv == "thinking":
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
        act = {i for i, t in self._tasks.items() if t.get("status") == "running"}
        for i in act:
            self._dot_a[i] = min(1.0, self._dot_a.get(i, 0.0) + dt * 5.0)
        for i in list(self._dot_a):
            if i not in act:
                self._dot_a[i] -= dt * 4.0
                if self._dot_a[i] <= 0:
                    del self._dot_a[i]
        phase = (self._conv == "thinking" or bool(act)) and not self._reduce
        if phase:
            self._phase = (self._phase + dt * 1.3) % 1.0

        self._sync_input()
        self.update()
        if self.state == "thinking" and not self._reduce:
            phase = True
        busy = (moving or self._glow > 0.0 or self._level > 0.01 or self._flash > 0.0
                or now < self._preview_until)
        want = 8 if busy else 33
        if self._timer.interval() != want:
            self._timer.setInterval(want)
        if not (moving or phase or self._level > 0.01 or self._glow > 0.0
                or self._running_count() or self._dot_a or self._conv == "thinking"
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
        pad = int(self._gspread) + 3          # contour glow reaches the spread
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
        if which in ("pin", "workspace", "convos"):
            idx = {"workspace": 0, "pin": 1, "convos": 2}[which]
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
        """Chat view: one quiet line for the first live task (opens its details
        inside the island)."""
        if self._view != "chat":
            return []
        r = self._panel()
        c = self._composer_rect()
        return [(tid, QRectF(r.left() + 14, c.top() - 10 - 34, r.width() - 28, 34))
                for tid in list(self._tasks)[:1]]

    # ── in-island task navigation ─────────────────────────────────────────

    _ACTIVE = ("running", "queued", "waiting")

    def _parents(self) -> list[dict]:
        rows = [r for r in self._rows.values()
                if not r.get("parent") or r["parent"] not in self._rows]
        rows.sort(key=lambda r: (r["status"] not in self._ACTIVE,
                                 r["status"] != "running",
                                 -(r.get("finished") or r.get("started") or 0)))
        return rows

    def _children(self, pid: str) -> list[dict]:
        seen, out = set(), []
        parent = self._rows.get(pid) or {}
        for cid in parent.get("children", []):
            if cid in self._rows and cid not in seen:
                seen.add(cid); out.append(self._rows[cid])
        for r in self._rows.values():
            if r.get("parent") == pid and r["id"] not in seen:
                seen.add(r["id"]); out.append(r)
        return out

    def snapshot_detail(self) -> str:
        return self._agent_id if self._view == "agent" else self._detail_id

    def _open_detail(self, tid: str):
        row = self._rows.get(tid)
        if not row:
            return
        parent = row.get("parent")
        if parent and parent in self._rows:
            self._detail_id, self._agent_id, self._view = parent, tid, "agent"
        else:
            self._detail_id, self._agent_id, self._view = tid, "", "task"
        self._list_scroll = 0.0
        self._sub = "events"
        self._remeasure()
        self.update()

    def _go_back(self):
        if self._view == "agent":
            self._view, self._agent_id = "task", ""
        elif self._view == "task":
            self._view, self._detail_id = "activity", ""
        self._list_scroll = 0.0
        self._remeasure()
        self.update()

    def _list_rows(self) -> list[dict]:
        if self._view == "activity":
            return self._parents()
        if self._view == "task":
            return self._children(self._detail_id)
        return []

    def _list_rects(self):
        body = self._body_rect()
        off = 0.0 if self._view == "activity" else 48.0
        out = []
        for i, row in enumerate(self._list_rows()):
            y = body.top() + off + 38 * i - self._list_scroll
            if y + 34 < body.top() + off or y > body.bottom():
                continue
            out.append((row["id"], QRectF(body.left() - 4, y, body.width() + 8, 34)))
        return out

    def _back_rect(self) -> QRectF:
        b = self._body_rect()
        return QRectF(b.left() - 4, b.top() - 1, 56, 22)

    def _cancel_rect(self) -> QRectF:
        b = self._body_rect()
        return QRectF(b.right() - 104, b.top() - 1, 108, 22)

    def _sub_rect(self, which: str) -> QRectF:
        b = self._body_rect()
        return QRectF(b.left() + (0 if which == "events" else 64), b.top() + 44, 60, 20)

    def _inspected(self) -> dict | None:
        return self._rows.get(self._agent_id if self._view == "agent" else self._detail_id)

    def _arm_cancel(self, tid: str):
        now = time.monotonic()
        if self._cancel_arm[0] == tid and now < self._cancel_arm[1]:
            self._cancel_arm = ("", 0.0)
            self.cancel_task.emit(tid)       # host re-validates and cancels
        else:
            self._cancel_arm = (tid, now + 3.0)
            QTimer.singleShot(3100, self.update)
        self.update()

    def _dur(self, row: dict) -> str:
        st = row.get("started") or 0
        if not st:
            return ""
        end = time.time() if row["status"] in self._ACTIVE else (row.get("finished") or time.time())
        s = int(max(0, end - st))
        return f"{s // 60}m {s % 60:02d}s" if s >= 60 else f"{s}s"

    def _status_text(self, row: dict) -> str:
        s = row["status"]
        if s == "running":
            return self._dur(row) or "Running"
        return {"queued": "Queued", "waiting": "Waiting", "done": "Done",
                "failed": "Failed", "cancelled": "Cancelled"}.get(s, s)

    @staticmethod
    def _row_colour(row: dict) -> QColor:
        return {"running": ACCENT, "done": OK, "failed": ERR}.get(row["status"], TEXT_3)

    def _role_name(self, row: dict) -> str:
        return (row.get("role") or "agent").replace("_", " ").title()

    def _paint_row(self, p: QPainter, tr: QRectF, row: dict, child: bool):
        hot = self._hot(tr)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(FILL_HI if hot else FILL)
        p.drawRoundedRect(tr, 10, 10)
        col = self._row_colour(row)
        box = QRectF(tr.left() + 11, tr.center().y() - 5.5, 11, 11)
        if row["status"] == "running" and not self._reduce:
            pen = QPen(col, 1.6)
            pen.setCapStyle(Qt.PenCapStyle.RoundCap)
            p.setPen(pen)
            p.setBrush(Qt.BrushStyle.NoBrush)
            p.drawArc(box, int(-self._phase * 360 * 16), 110 * 16)
        else:
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(col)
            p.drawEllipse(box.center(), 3.5, 3.5)
        title = self._role_name(row) if child else row["title"]
        stage = row["stage"] if child else (
            f"{len(self._children(row['id']))} agents" if self._children(row["id"]) else row["stage"])
        owner = self._owner_label(row) if not child else ""
        if owner:
            stage = f"{owner} · {stage}" if stage else owner
        p.setFont(_font(12.5, QFont.Weight.Medium))
        p.setPen(TEXT)
        fm = QFontMetrics(p.font())
        tw = min(fm.horizontalAdvance(title) + 6, int(tr.width() * 0.5))
        p.drawText(QRectF(tr.left() + 32, tr.top(), tw, tr.height()),
                   Qt.AlignmentFlag.AlignVCenter,
                   fm.elidedText(title, Qt.TextElideMode.ElideRight, tw))
        p.setFont(_font(12, QFont.Weight.Normal))
        p.setPen(TEXT_2)
        fm2 = QFontMetrics(p.font())
        sx = tr.left() + 32 + tw + 10
        sw = int(tr.right() - 74 - sx)
        if sw > 20:
            p.drawText(QRectF(sx, tr.top(), sw, tr.height()), Qt.AlignmentFlag.AlignVCenter,
                       fm2.elidedText(stage, Qt.TextElideMode.ElideRight, sw))
        p.setPen(col if row["status"] in ("done", "failed") else TEXT_3)
        p.drawText(QRectF(tr.right() - 72, tr.top(), 60, tr.height()),
                   Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignRight,
                   self._status_text(row))

    # ── conversations (5.1) ───────────────────────────────────────────────
    def set_conversations(self, rows: list, active_title: str = ""):
        """Qt thread. rows: [{"id","title","active"}], most recent first."""
        self._convos = [dict(r) for r in (rows or [])][:5]
        self._conv_title = active_title or ""
        if self._view == "convos":
            self._remeasure()
        self.update()

    def _owner_label(self, row: dict) -> str:
        """Chat that owns a task, shown only when it isn't the active chat."""
        cid = str(row.get("conversation_id") or "")
        if not cid:
            return ""
        for c in getattr(self, "_convos", []) or []:
            if c.get("id") == cid:
                return "" if c.get("active") else f"↳ {c.get('title') or 'Other chat'}"
        return "↳ Other chat"

    def clear_conversation_view(self):
        self._you = self._reply = self._line = ""
        self._scroll = 0.0
        self._schedule_measure()
        self.update()

    def _convo_rects(self):
        body = self._body_rect()
        out = [("__new__", QRectF(body.left() - 4, body.top(), body.width() + 8, 26))]
        for i, row in enumerate(self._convos[:5]):
            y = body.top() + 30 + 34 * i
            if y > body.bottom():
                break
            out.append((row["id"], QRectF(body.left() - 4, y, body.width() + 8, 30)))
        return out

    def _paint_convos(self, p: QPainter, body: QRectF):
        fm_w = body.width() - 20
        for key, r in self._convo_rects():
            hot = self._hot(r)
            if hot:
                p.setPen(Qt.PenStyle.NoPen)
                p.setBrush(FILL_HI)
                p.drawRoundedRect(r, 8, 8)
            if key == "__new__":
                p.setFont(_font(12, QFont.Weight.Medium))
                p.setPen(TEXT if hot else TEXT_2)
                p.drawText(r.adjusted(8, 0, 0, 0), Qt.AlignmentFlag.AlignVCenter, "+  New chat")
                continue
            row = next((c for c in self._convos if c["id"] == key), None)
            if not row:
                continue
            p.setFont(_font(12.5, QFont.Weight.DemiBold if row.get("active") else QFont.Weight.Normal))
            p.setPen(TEXT if row.get("active") or hot else TEXT_2)
            title = QFontMetrics(p.font()).elidedText(row.get("title") or "Conversation",
                                                      Qt.TextElideMode.ElideRight, int(fm_w))
            p.drawText(r.adjusted(8, 0, -8, 0), Qt.AlignmentFlag.AlignVCenter, title)
            if row.get("active"):
                p.setPen(Qt.PenStyle.NoPen)
                p.setBrush(ACCENT)
                p.drawEllipse(QPointF(r.right() - 10, r.center().y()), 2.5, 2.5)

    def _paint_activity(self, p: QPainter, body: QRectF):
        """Activity → Parent task → Agent details (events | result), all inside
        the island.  Every field is from the authoritative task snapshot."""
        if self._view == "activity":
            rows = self._list_rows()
            if not rows:
                p.setFont(_font(13, QFont.Weight.Medium))
                p.setPen(TEXT_2)
                p.drawText(QRectF(body.left(), body.top() + 2, body.width(), 20), 0, "Nothing running")
                p.setFont(_font(11.5, QFont.Weight.Normal))
                p.setPen(TEXT_3)
                p.drawText(QRectF(body.left(), body.top() + 24, body.width(), 30),
                           Qt.TextFlag.TextWordWrap,
                           "Agents appear here only while they actually run.")
                return
            for tid, tr in self._list_rects():
                self._paint_row(p, tr, self._rows[tid], child=False)
            return
        row = self._inspected()
        br = self._back_rect()
        p.setFont(_font(12, QFont.Weight.Medium))
        p.setPen(TEXT if self._hot(br) else TEXT_2)
        p.drawText(br, Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft, "‹  Back")
        if not row:
            p.setPen(TEXT_3)
            p.drawText(QRectF(body.left(), body.top() + 34, body.width(), 20), 0,
                       "This task is no longer available.")
            return
        fm = QFontMetrics(p.font())
        title = self._role_name(row) if self._view == "agent" else row["title"]
        p.setFont(_font(13, QFont.Weight.DemiBold))
        p.setPen(TEXT)
        fm = QFontMetrics(p.font())
        tx = br.right() + 6
        tw = int(self._cancel_rect().left() - tx - 6)
        p.drawText(QRectF(tx, br.top(), tw, br.height()), Qt.AlignmentFlag.AlignVCenter,
                   fm.elidedText(title, Qt.TextElideMode.ElideRight, tw))
        if row["status"] in self._ACTIVE:
            cr = self._cancel_rect()
            armed = self._cancel_arm[0] == row["id"] and time.monotonic() < self._cancel_arm[1]
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(QColor(255, 90, 80, 70 if armed else 34))
            p.drawRoundedRect(cr, 11, 11)
            p.setFont(_font(11, QFont.Weight.DemiBold))
            p.setPen(ERR)
            p.drawText(cr, Qt.AlignmentFlag.AlignCenter, "Tap to confirm" if armed else "Cancel")
        # status line
        p.setFont(_font(12, QFont.Weight.Medium))
        p.setPen(self._row_colour(row))
        line_y = body.top() + 26
        st = self._status_text(row)
        p.drawText(QRectF(body.left(), line_y, 80, 16), 0, st)
        p.setFont(_font(12, QFont.Weight.Normal))
        p.setPen(TEXT_2)
        fm = QFontMetrics(p.font())
        extra = row["stage"]
        deps = [self._rows[d]["title"] for d in row.get("depends_on", []) if d in self._rows]
        if row["status"] == "waiting" and deps:
            extra = "Waiting on " + ", ".join(deps)
        w = int(body.width() - 86)
        p.drawText(QRectF(body.left() + 84, line_y, w, 16), 0,
                   fm.elidedText(extra, Qt.TextElideMode.ElideRight, w))
        if self._view == "task":
            kids = self._list_rects()
            if kids:
                for tid, tr in kids:
                    self._paint_row(p, tr, self._rows[tid], child=True)
            else:
                p.setFont(_font(12, QFont.Weight.Normal))
                p.setPen(TEXT_2)
                text = row["result"] or row["error"] or "No sub-agents for this task."
                p.drawText(QRectF(body.left(), body.top() + 50, body.width(), body.height() - 50),
                           Qt.TextFlag.TextWordWrap, text[:400])
            return
        # agent view: Events | Result
        for which, label in (("events", "Events"), ("result", "Result")):
            sr = self._sub_rect(which)
            sel = self._sub == which
            p.setPen(Qt.PenStyle.NoPen)
            if sel:
                p.setBrush(QColor(255, 255, 255, 34))
                p.drawRoundedRect(sr, 9, 9)
            p.setFont(_font(11, QFont.Weight.DemiBold if sel else QFont.Weight.Medium))
            p.setPen(TEXT if sel else (TEXT_2 if self._hot(sr) else TEXT_3))
            p.drawText(sr, Qt.AlignmentFlag.AlignCenter, label)
        area = QRectF(body.left(), body.top() + 72, body.width(), body.height() - 72)
        p.save()
        p.setClipRect(area)
        if self._sub == "events":
            evs = row["events"][-4:]
            if not evs:
                p.setPen(TEXT_3)
                p.setFont(_font(12, QFont.Weight.Normal))
                p.drawText(area, 0, "No events recorded yet.")
            st0 = row.get("started") or 0
            for i, e in enumerate(evs):
                y = area.top() + i * 17
                rel = int(max(0, (e["t"] - st0))) if st0 and e["t"] else 0
                p.setFont(_font(11, QFont.Weight.Normal))
                p.setPen(TEXT_3)
                p.drawText(QRectF(area.left(), y, 40, 16), 0, f"+{rel}s")
                p.setPen(TEXT_2)
                fm = QFontMetrics(p.font())
                ew = int(area.width() - 44)
                p.drawText(QRectF(area.left() + 44, y, ew, 16), 0,
                           fm.elidedText(e["text"], Qt.TextElideMode.ElideRight, ew))
        else:
            text = row["result"] or row["error"]
            if not text:
                text = "Still working; no result yet." if row["status"] in self._ACTIVE else "No result recorded."
            if row["artifacts"]:
                text += "\n\nFiles: " + ", ".join(row["artifacts"][:4])
            p.setFont(_font(12, QFont.Weight.Normal))
            p.setPen(ERR if (row["error"] and not row["result"]) else TEXT_2)
            p.drawText(area, Qt.TextFlag.TextWordWrap, text[:500])
        p.restore()

    def apply_snapshot(self, rows):
        """Authoritative task state (from the task store, not a replayed event
        stream): replaces the island's view of running/queued/waiting/finished."""
        now_m, now_w = time.monotonic(), time.time()
        rows = [r for r in (rows or []) if isinstance(r, dict) and r.get("id")]
        self._rows = {r["id"]: r for r in rows}
        active = {}
        for r in rows:
            if r["status"] in self._ACTIVE:
                prev = self._tasks.get(r["id"], {})
                st = r.get("started") or 0
                t0 = (now_m - max(0.0, now_w - st)) if (st and r["status"] == "running") \
                    else prev.get("t0") or now_m
                active[r["id"]] = {"title": r["title"], "stage": r["stage"],
                                   "status": r["status"], "t0": t0}
        ended = [i for i in self._tasks if i not in active]
        self._tasks = active
        if self._snap_seen:
            for i in ended:
                r = self._rows.get(i)
                if r and r["status"] in ("done", "failed", "cancelled") and (
                        not r.get("parent") or r["parent"] not in self._rows):
                    ok = r["status"] == "done"
                    verb = {"done": "Finished", "failed": "Failed"}.get(r["status"], "Cancelled")
                    self._line = f"{verb} · {r['title']}"
                    self._done_ok = ok
                    self._done_until = now_m + 3.5
                    self._flash = 1.0 if ok else 0.6
                    QTimer.singleShot(3600, self._apply_state)
        self._snap_seen = True
        if self._view in ("task", "agent") and self._detail_id not in self._rows:
            self._view, self._detail_id, self._agent_id = "activity", "", ""
        if self.hover.is_open:
            self._schedule_measure()
            self.state = display_state(
                approval=self._approval, conversation=self._conv,
                done=now_m < self._done_until,
                tasks=self._running_count(), offline=self._offline)
            self._kick()
            self.update()
        else:
            self._apply_state()
            self._kick()

    def on_action(self, event):
        """Real desktop action (dispatch/intent/failure) → right wing caption.
        Captions never contain typed text."""
        try:
            from gui.cursor_motion import normalize_event, caption
            beat = normalize_event(event)
        except Exception:
            return
        if beat is None or beat.kind not in (
                "point", "highlight", "intent", "dispatched", "failed", "type", "scroll"):
            return
        self._action = caption(beat)[:48]
        self._action_bad = beat.kind == "failed"
        self._action_until = time.monotonic() + 2.6
        QTimer.singleShot(2700, self._apply_state)
        if self.hover.is_open:
            self.update()
        else:
            self._apply_state()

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
            self._paint_compact(p, r)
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
                           self._gstyle, self._gcol, self._gk,
                           spread=self._gspread, softness=self._gsoft)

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
        """Horizontal-only activity: content sits either side of the camera
        cutout, inside the menu-bar band.  Left: real running agents.  Right:
        what is actually happening."""
        rw, rh = self._rest_size()
        wing = (r.width() - rw) / 2
        if wing < 16:
            return
        p.setOpacity(self._compact.value * min(1.0, (wing - 16) / 40))
        now = time.monotonic()
        cy = rh / 2
        x = r.left() + 12
        run = [t for t in self._tasks.values() if t.get("status") == "running"]
        if self._conv == "thinking":
            pen = QPen(TEXT_2, 1.5)
            pen.setCapStyle(Qt.PenCapStyle.RoundCap)
            p.setPen(pen)
            p.setBrush(Qt.BrushStyle.NoBrush)
            box = QRectF(x, cy - 5.5, 11, 11)
            if self._reduce:
                p.drawEllipse(box)
            else:
                p.drawArc(box, int(-self._phase * 360 * 16), 120 * 16)
            x += 19
        p.setPen(Qt.PenStyle.NoPen)
        if self._dot_a:
            # one minimal agent mark; slow breathing only while real agents run
            lvl = max(self._dot_a.values())
            pulse = 1.0 if self._reduce else 0.75 + 0.25 * math.sin(self._phase * 2 * math.pi)
            c = QColor(PEARL)
            c.setAlphaF(max(0.0, min(1.0, lvl)) * 0.95 * pulse)
            pen = QPen(c, 1.5)
            pen.setCapStyle(Qt.PenCapStyle.RoundCap)
            p.setPen(pen)
            p.setBrush(Qt.BrushStyle.NoBrush)
            p.drawEllipse(QPointF(x + 4, cy), 4.5, 4.5)
            c2 = QColor(c)
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(c2)
            p.drawEllipse(QPointF(x + 4, cy), 1.8, 1.8)
            x += 12
        if not self._dot_a and self._conv != "thinking":
            if now < self._done_until:
                col = OK if self._done_ok else ERR
                pen = QPen(col, 1.8)
                pen.setCapStyle(Qt.PenCapStyle.RoundCap)
                pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
                p.setPen(pen)
                if self._done_ok:
                    p.drawPolyline([QPointF(x, cy), QPointF(x + 3.5, cy + 3.5), QPointF(x + 10, cy - 4)])
                else:
                    p.drawLine(QPointF(x, cy - 4), QPointF(x + 8, cy + 4))
                    p.drawLine(QPointF(x + 8, cy - 4), QPointF(x, cy + 4))
            else:
                p.setBrush(ERR if self._offline else ACCENT)
                p.drawEllipse(QPointF(x + 3, cy), 3, 3)
        # right wing text
        text, col = "", TEXT
        if self._approval:
            text, col = "Needs you", ACCENT
        elif self._action and now < self._action_until:
            text, col = self._action, (ERR if self._action_bad else TEXT)
        elif now < self._done_until:
            text, col = self._line, (OK if self._done_ok else ERR)
        elif run:
            pass  # collapsed state shows only the single agent mark
        elif self._conv == "thinking":
            text, col = "Thinking", TEXT_2
        elif self._offline:
            text, col = "Reconnecting", TEXT_2
        if text:
            p.setFont(_font(11.5, QFont.Weight.Medium))
            p.setPen(col)
            tr = QRectF(r.right() - wing + 6, 0, wing - 16, rh)
            fm = QFontMetrics(p.font())
            p.drawText(tr, Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft,
                       fm.elidedText(text, Qt.TextElideMode.ElideRight, int(tr.width())))
        p.setOpacity(1.0)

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
        elif kind == "convos":           # two stacked lines = conversation list
            for dy in (-3.5, 0.5, 4.5):
                p.drawLine(QPointF(c.x() - 5, c.y() + dy), QPointF(c.x() + 5, c.y() + dy))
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
            sel = (self._view in ("chat", "convos")) == (seg == "seg_chat")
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
            self._paint_icon_btn(p, self._btn_rect("convos"), "convos", self._view == "convos")

        body = self._body_rect()
        tasks = self._task_rects()
        y = body.top()
        p.save()
        p.setClipRect(body.adjusted(0, -2, 0, 2))
        if self._view == "convos":
            self._paint_convos(p, body)
        elif self._view != "chat":
            self._paint_activity(p, body)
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
