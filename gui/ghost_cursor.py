"""Passive, output-only visual pointer for real desktop actions.

The action layer may call :meth:`observe_dispatched` after it has actually sent
an input event. This widget never reads the screen, moves the system cursor,
or synthesizes input. It only paints a short-lived visualization of the event
it was given.

Coordinate contract:
* macOS events are Quartz/AX points; Qt screen geometry is logical points.
* Linux events are screenview mouse pixels (X11); mapping uses measured
  monitor-to-Qt geometry ratios and refuses inconsistent mappings.
* Windows events are physical pixels from the per-monitor-v2 screenview
  thread; each display's Qt DPR must agree with its measured pixel/DIP ratio.
"""
from __future__ import annotations

import math
import os
import platform
import time
from dataclasses import dataclass
from collections import deque
from typing import Mapping, Optional

from PyQt6.QtCore import QPoint, QPointF, QRectF, Qt, QTimer, pyqtSignal
from PyQt6.QtGui import QFont, QColor, QGuiApplication, QPainter, QPainterPath, QPen
from PyQt6.QtWidgets import QWidget


_ALLOWED_PHASES = {"move", "hover", "drag_move", "down", "up", "click",
                   "right_click", "double_click", "scroll", "type"}
# Guidance phases are OBSERVATIONS of a verified Accessibility target, not
# input. They require ``observed=True`` (never ``delivered``) and are drawn as
# a pointer plus target outline with no click ripple, so pointing can never
# be mistaken for a click.
_GUIDANCE_PHASES = {"point", "highlight", "explain"}
_ACTION_NAMES = {"move": "Move", "hover": "Point", "click": "Click",
                 "right_click": "Right-click", "double_click": "Double-click",
                 "scroll": "Scroll", "type": "Type", "drag_move": "Drag",
                 "down": "Press", "up": "Release",
                 "point": "Here", "highlight": "Look here", "explain": "This is"}
_CURSOR_HOLD_SECONDS = 3.5  # mirrors CursorSettings.hold
_GUIDANCE_HOLD_SECONDS = 7.0
_MOVE_SECONDS = 0.55
_PLATFORM = {"Windows": "windows", "Darwin": "mac", "Linux": "linux"}.get(
    platform.system(), "unsupported")


@dataclass(frozen=True)
class PointerEvent:
    """A fact emitted by the action dispatcher after a real input dispatch.

    Coordinates are in the canonical mouse space used by ``core.screenact``.
    ``delivered`` must be true; failed or merely planned actions are ignored.
    ``label`` should be a short accessibility target label, never a command or
    the contents of a text field.
    """

    phase: str
    x: int
    y: int
    delivered: bool
    label: str = ""
    origin: str = ""
    button: str = ""
    from_x: Optional[int] = None
    from_y: Optional[int] = None
    rect: Optional[tuple[int, int, int, int]] = None
    guidance: bool = False


def map_mouse_to_qt_local(
    x: float,
    y: float,
    monitor: Mapping[str, float],
    qt_geometry: tuple[float, float, float, float],
    *,
    platform_name: str,
    device_pixel_ratio: float = 1.0,
) -> Optional[tuple[float, float]]:
    """Map a canonical mouse point to one QScreen's local logical coordinates.

    ``monitor`` is one entry from ``core.screenview.monitors()[1:]`` and
    ``qt_geometry`` is ``(left, top, width, height)`` from QScreen.geometry().
    Returns None when the point is outside the monitor or the coordinate scales
    cannot be reconciled. The function is pure so its semantics can be tested
    without starting a GUI or touching the desktop.
    """
    try:
        left = float(monitor["left"])
        top = float(monitor["top"])
        width = float(monitor["width"])
        height = float(monitor["height"])
        qleft, qtop, qwidth, qheight = map(float, qt_geometry)
        x, y = float(x), float(y)
        dpr = float(device_pixel_ratio)
    except (KeyError, TypeError, ValueError):
        return None
    if (not all(math.isfinite(v) for v in
                (left, top, width, height, qleft, qtop, qwidth, qheight, x, y, dpr))
            or width <= 0 or height <= 0 or qwidth <= 0 or qheight <= 0 or dpr <= 0):
        return None
    if not (left <= x < left + width and top <= y < top + height):
        return None

    scale_x, scale_y = width / qwidth, height / qheight
    # The display's measured physical-pixel/logical-unit scale must be
    # consistent in both axes. A non-uniform transform is not a safe pointer
    # mapping, regardless of what the OS reports.
    if abs(scale_x - scale_y) > max(0.04, max(scale_x, scale_y) * 0.03):
        return None
    if platform_name == "mac":
        # screenview's mouse units and Qt's screen geometry are both points.
        if abs(scale_x - 1.0) > 0.08:
            return None
    elif platform_name == "windows":
        # screenview uses per-monitor-v2 physical pixels; Qt paints in DIPs.
        if abs(scale_x - dpr) > max(0.08, dpr * 0.04):
            return None
    elif platform_name == "linux":
        # X11 mouse coordinates are pixels. A Qt scale factor is accepted only
        # when the monitor bounds provide a consistent measured conversion.
        if scale_x < 0.5 or scale_x > 4.0:
            return None
    else:
        return None

    local_x = (x - left) / scale_x
    local_y = (y - top) / scale_y
    if not (0 <= local_x < qwidth and 0 <= local_y < qheight):
        return None
    return local_x, local_y


def map_screen_local_to_widget_local(
    screen_local: tuple[float, float],
    screen_geometry: tuple[float, float, float, float],
    widget_global_origin: tuple[float, float],
) -> Optional[tuple[float, float]]:
    """Map a point within a QScreen to the overlay QWidget's actual local space.

    The overlay is a top-level tool window owned by the HUD. Its native origin
    may differ from ``QScreen.geometry().topLeft()`` on macOS even after
    ``setGeometry`` (AppKit safe-area/window placement). Painting the screen
    local point directly silently shifts the ghost. Use the measured widget
    global origin so the painted global point remains the requested QScreen
    point.
    """
    try:
        x, y = map(float, screen_local)
        left, top, width, height = map(float, screen_geometry)
        origin_x, origin_y = map(float, widget_global_origin)
    except (TypeError, ValueError):
        return None
    values = (x, y, left, top, width, height, origin_x, origin_y)
    if not all(math.isfinite(value) for value in values) or width <= 0 or height <= 0:
        return None
    if not (0 <= x < width and 0 <= y < height):
        return None
    return left + x - origin_x, top + y - origin_y


def _load_settings():
    """Read optional ``config/ghost_cursor.json`` and the macOS reduce-motion flag."""
    from gui.cursor_motion import CursorSettings
    import json
    settings = CursorSettings()
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        "config", "ghost_cursor.json")
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        for key in ("size", "speed", "demo", "min_dwell", "demo_dwell", "hold",
                    "guidance_hold", "max_queue"):
            if key in data:
                setattr(settings, key, type(getattr(settings, key))(data[key]))
        if isinstance(data.get("accent"), (list, tuple)) and len(data["accent"]) == 3:
            settings.accent = tuple(max(0, min(255, int(v))) for v in data["accent"])
    except (OSError, ValueError, TypeError):
        pass
    if platform.system() == "Darwin":
        try:
            from AppKit import NSWorkspace
            settings.reduced_motion = bool(
                NSWorkspace.sharedWorkspace().accessibilityDisplayShouldReduceMotion())
        except Exception:
            pass
    return settings.clamp()


class GhostCursorOverlay(QWidget):
    """A click-through Qt overlay that visualizes observer events only.

    Producers call ``observe_dispatched`` / ``observe_guidance`` / ``observe``
    from any thread. A queued signal moves everything to the GUI thread, where
    a bounded :class:`~gui.cursor_motion.Choreographer` gives every beat a
    minimum dwell so rapid Accessibility actions remain visible, and a
    critically damped spring moves the cursor continuously between targets.
    The frame timer only runs while something is on screen (zero idle cost).
    """

    _incoming = pyqtSignal(object)
    mapping_failed = pyqtSignal(str)

    def __init__(self, parent=None):
        super().__init__(parent)
        from gui.cursor_motion import Choreographer, Spring2D
        self.setObjectName("GhostCursorOverlay")
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
        if platform.system() == "Darwin":
            self.setAttribute(Qt.WidgetAttribute.WA_MacAlwaysShowToolWindow, True)
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        flags = (Qt.WindowType.Tool | Qt.WindowType.FramelessWindowHint
                 | Qt.WindowType.WindowStaysOnTopHint
                 | Qt.WindowType.WindowDoesNotAcceptFocus)
        transparent_flag = getattr(Qt.WindowType, "WindowTransparentForInput", None)
        if transparent_flag is not None:
            flags |= transparent_flag
        self.setWindowFlags(flags)

        self.settings = _load_settings()
        self._choreo = Choreographer(self.settings)
        self._spring = Spring2D(omega=self.settings.stiffness)
        self._screen = None
        self._position: Optional[QPointF] = None
        self._beat = None                       # active Beat (widget-local coords)
        self._target_rect: Optional[QRectF] = None
        self._label = ""
        self._step = ""
        self._ripples: list[tuple[QPointF, float, bool]] = []  # point, born, failed
        self._last_frame = 0.0
        self._last_mapping_error = ""
        self._passive_window_id = None
        self.frame_times: deque = deque(maxlen=240)   # measured paint intervals
        self.latencies: deque = deque(maxlen=64)      # event emit -> first paint

        self._incoming.connect(self._apply_event, Qt.ConnectionType.QueuedConnection)
        self._frame_timer = QTimer(self)
        self._frame_timer.setTimerType(Qt.TimerType.PreciseTimer)
        self._frame_timer.setInterval(8)              # ≤120 Hz on ProMotion
        self._frame_timer.timeout.connect(self._tick)

    # ── public, thread-safe producers ─────────────────────────────────────
    def observe(self, event: Mapping) -> None:
        """Queue any cursor event (new ``kind`` vocabulary or legacy phase)."""
        from gui.cursor_motion import normalize_event
        beat = normalize_event(event)
        if beat is not None:
            self._incoming.emit((beat, time.monotonic()))

    def observe_dispatched(self, event: PointerEvent | Mapping) -> None:
        """Legacy entry point; failed or merely planned input is ignored."""
        if isinstance(event, PointerEvent):
            event = {"phase": event.phase, "x": event.x, "y": event.y,
                     "delivered": event.delivered, "label": event.label,
                     "rect": event.rect, "observed": event.guidance}
        if isinstance(event, Mapping):
            self.observe(event)

    def observe_guidance(self, event: Mapping) -> None:
        if isinstance(event, Mapping) and event.get("observed") is True and not event.get("delivered"):
            self.observe(event)

    def set_demo_mode(self, enabled: bool) -> None:
        self.settings.demo = bool(enabled)
        self._spring.omega = self.settings.stiffness

    # ── mapping (unchanged, validated) ────────────────────────────────────
    def _display_mapping(self, x: int, y: int):
        if _PLATFORM == "linux":
            session = os.environ.get("XDG_SESSION_TYPE", "").strip().lower()
            if session == "wayland":
                return None
            app = QGuiApplication.instance()
            if app is not None and "wayland" in app.platformName().lower():
                return None

        try:
            from core import screenview
            all_monitors = screenview.monitors()
        except Exception:
            return None
        monitors = all_monitors[1:] if len(all_monitors) > 1 else all_monitors
        app = QGuiApplication.instance()
        qt_screens = list(app.screens()) if app is not None else []
        if len(monitors) != len(qt_screens) or not monitors:
            return None

        containing = [m for m in monitors
                      if m.get("left", 0) <= x < m.get("left", 0) + m.get("width", 0)
                      and m.get("top", 0) <= y < m.get("top", 0) + m.get("height", 0)]
        if len(containing) != 1:
            return None
        monitor = containing[0]
        virtual = all_monitors[0] if len(all_monitors) > 1 else monitor
        qt_virtual = qt_screens[0].virtualGeometry()

        candidates = []
        for screen in qt_screens:
            geo = screen.geometry()
            dpr = float(screen.devicePixelRatio() or 1.0)
            local = map_mouse_to_qt_local(
                x, y, monitor, (geo.x(), geo.y(), geo.width(), geo.height()),
                platform_name=_PLATFORM, device_pixel_ratio=dpr,
            )
            if local is None:
                continue
            if _PLATFORM == "mac":
                # Both coordinate spaces use global points; match the exact
                # origin instead of guessing from equal-size display centers.
                if (geo.x(), geo.y()) == (monitor["left"], monitor["top"]):
                    candidates.append((0.0, screen, local))
                continue
            # Resolve equal-size displays by their relative position in the
            # full desktop. If the monitor ordering/scale still leaves a tie,
            # fail closed instead of painting over the wrong display.
            vwidth = max(1.0, float(virtual.get("width", 0)))
            vheight = max(1.0, float(virtual.get("height", 0)))
            center_x = (float(monitor["left"]) + float(monitor["width"]) / 2
                        - float(virtual.get("left", 0))) / vwidth
            center_y = (float(monitor["top"]) + float(monitor["height"]) / 2
                        - float(virtual.get("top", 0))) / vheight
            qwidth = max(1.0, float(qt_virtual.width()))
            qheight = max(1.0, float(qt_virtual.height()))
            qcenter_x = (geo.x() + geo.width() / 2 - qt_virtual.x()) / qwidth
            qcenter_y = (geo.y() + geo.height() / 2 - qt_virtual.y()) / qheight
            score = math.hypot(center_x - qcenter_x, center_y - qcenter_y)
            candidates.append((score, screen, local))

        if not candidates:
            return None
        candidates.sort(key=lambda row: row[0])
        if len(candidates) > 1 and candidates[1][0] - candidates[0][0] < 0.025:
            return None
        _, screen, local = candidates[0]
        return screen, local

    def _register_passive_window(self) -> None:
        if platform.system() != "Darwin" or QGuiApplication.platformName() != "cocoa":
            return
        from core import screenview
        try:
            import objc
            from ctypes import c_void_p
            view = objc.objc_object(c_void_p=c_void_p(int(self.winId())))
            window = view.window()
            if window is None:
                return
            # Float above normal app windows (System Settings, TextEdit...) on
            # every Space, stay click-through, and never become key/main.
            window.setIgnoresMouseEvents_(True)
            try:
                window.setLevel_(25)  # NSStatusWindowLevel
                # canJoinAllSpaces | stationary | ignoresCycle | fullScreenAuxiliary
                window.setCollectionBehavior_((1 << 0) | (1 << 4) | (1 << 6) | (1 << 8))
                window.setHidesOnDeactivate_(False)
            except Exception:
                pass
            if not window.ignoresMouseEvents():
                return
            window_id = int(window.windowNumber())
            if window_id > 0:
                self._passive_window_id = window_id
                screenview._passive_mac_window_ids.add(window_id)
        except Exception:
            pass  # Keep the self-click guard if the bridge is unavailable.

    def _register_passive_window(self) -> None:
        if platform.system() != "Darwin" or QGuiApplication.platformName() != "cocoa":
            return
        from core import screenview
        try:
            import objc
            from ctypes import c_void_p
            view = objc.objc_object(c_void_p=c_void_p(int(self.winId())))
            window = view.window()
            if window is None:
                return
            # Float above normal app windows (System Settings, TextEdit...) on
            # every Space, stay click-through, and never become key/main.
            window.setIgnoresMouseEvents_(True)
            try:
                window.setLevel_(25)  # NSStatusWindowLevel
                # canJoinAllSpaces | stationary | ignoresCycle | fullScreenAuxiliary
                window.setCollectionBehavior_((1 << 0) | (1 << 4) | (1 << 6) | (1 << 8))
                window.setHidesOnDeactivate_(False)
            except Exception:
                pass
            if not window.ignoresMouseEvents():
                return
            window_id = int(window.windowNumber())
            if window_id > 0:
                self._passive_window_id = window_id
                screenview._passive_mac_window_ids.add(window_id)
        except Exception:
            pass  # Keep the self-click guard if the bridge is unavailable.

    def _clear(self) -> None:
        self._frame_timer.stop()
        self._choreo.cancel()
        self._position = None
        self._screen = None
        self._beat = None
        self._ripples.clear()
        self._target_rect = None
        self._label = self._step = ""
        self.hide()
        if self._passive_window_id is not None:
            from core import screenview
            screenview._passive_mac_window_ids.discard(self._passive_window_id)
            self._passive_window_id = None

    def _apply_event(self, payload) -> None:
        if payload is None:
            self._clear()
            return
        beat, emitted = payload
        if beat.kind == "cancel":
            self._clear()                       # immediate cleanup
            return
        beat.emitted = emitted
        self._choreo.push(beat, time.monotonic())
        self._tick()
        if not self._frame_timer.isActive():
            self._last_frame = time.monotonic()
            self._frame_timer.start()

    def _map_point(self, x: float, y: float):
        """Desktop point -> (screen, widget-local QPointF) or None (fail closed)."""
        mapped = self._display_mapping(int(x), int(y))
        if mapped is None:
            return None
        screen, screen_local = mapped
        geo = screen.geometry()
        if self._screen is not screen or self.geometry() != geo:
            handle = self.windowHandle()
            if handle is not None and handle.screen() is not screen:
                handle.setScreen(screen)
            self.setGeometry(geo)
        origin = self.mapToGlobal(QPoint(0, 0))
        local = map_screen_local_to_widget_local(
            screen_local, (geo.x(), geo.y(), geo.width(), geo.height()),
            (origin.x(), origin.y()))
        if local is None:
            return None
        if (abs(origin.x() + local[0] - geo.x() - screen_local[0]) > 1.0
                or abs(origin.y() + local[1] - geo.y() - screen_local[1]) > 1.0):
            return None
        return screen, QPointF(*local)

    def _activate(self, beat) -> None:
        from gui.cursor_motion import caption
        mapped = self._map_point(beat.x, beat.y)
        if mapped is None:
            message = ("Ghost cursor hidden: this desktop point could not be mapped "
                       "to one Qt display safely.")
            if message != self._last_mapping_error:
                self._last_mapping_error = message
                self.mapping_failed.emit(message)
            self._beat = None
            return
        self._last_mapping_error = ""
        screen, local = mapped
        if self._position is None or self._screen is not screen or self.settings.reduced_motion:
            # First appearance: start a short way off so the motion is visible.
            if self._position is None and not self.settings.reduced_motion:
                self._spring.snap(local.x() - 60, local.y() + 40)
            else:
                self._spring.snap(local.x(), local.y())
        self._spring.omega = self.settings.stiffness
        self._spring.target(local.x(), local.y())
        self._screen = screen
        self._beat = beat
        self._label = caption(beat)
        self._step = beat.step
        self._target_rect = None
        if beat.rect is not None:
            rx, ry, rw, rh = beat.rect
            self._target_rect = QRectF(local.x() - (beat.x - rx), local.y() - (beat.y - ry), rw, rh)
        if beat.kind in {"dispatched", "failed", "type", "scroll"}:
            self._ripples.append((QPointF(local), time.monotonic(), beat.kind == "failed"))
            self._ripples = self._ripples[-4:]
        if not self.isVisible():
            self.show()
            self._register_passive_window()
        self._pending_latency = getattr(beat, "emitted", None)

    def _tick(self) -> None:
        now = time.monotonic()
        dt = now - self._last_frame if self._last_frame else 0.0
        self._last_frame = now
        if self._frame_timer.isActive() and dt > 0:
            self.frame_times.append(dt)
        beat = self._choreo.advance(now)
        if beat is not None:
            self._activate(beat)
        if self._choreo.expired(now) or (self._beat is None and self._choreo.idle):
            self._clear()
            return
        if self._beat is None:
            return
        self._spring.step(dt)
        self._position = QPointF(self._spring.x, self._spring.y)
        self._ripples = [r for r in self._ripples if now - r[1] < 0.7]
        self.update()

    def paintEvent(self, _event) -> None:
        if self._position is None or self._beat is None:
            return
        pending = getattr(self, "_pending_latency", None)
        if pending:
            self.latencies.append(time.monotonic() - pending)
            self._pending_latency = None
        now = time.monotonic()
        s = self.settings
        kind = self._beat.kind
        ar, ag, ab = s.accent
        accent = QColor(255, 69, 58) if kind == "failed" else QColor(ar, ag, ab)
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        point = self._position
        arrived = self._spring.settled or self._spring.speed < 40
        pulse = 0.0 if s.reduced_motion else 0.5 + 0.5 * math.sin(now * 4.2)

        # Target outline: solid for verified targets, dashed for intent.
        if self._target_rect is not None:
            box = self._target_rect.adjusted(-6, -5, 6, 5)
            outline = QColor(accent)
            outline.setAlphaF(0.95 if arrived else 0.4)
            pen = QPen(outline, 2.5)
            if kind == "intent":
                pen.setStyle(Qt.PenStyle.DashLine)
            p.setPen(pen)
            fill = QColor(accent)
            fill.setAlphaF((0.10 + 0.08 * pulse) if arrived else 0.04)
            p.setBrush(fill)
            p.drawRoundedRect(box, 8, 8)
            if arrived and kind in {"point", "highlight"} and not s.reduced_motion:
                halo = QColor(accent)
                halo.setAlphaF(0.25 * (1 - pulse))
                p.setPen(QPen(halo, 6.0))
                p.setBrush(Qt.BrushStyle.NoBrush)
                p.drawRoundedRect(box.adjusted(-3 * pulse, -3 * pulse, 3 * pulse, 3 * pulse), 10, 10)

        # Ripples: only for delivered (or explicitly failed) input.
        for rp, born, failed in self._ripples:
            age = (now - born) / 0.7
            for k in (0.0, 0.25):
                a = age - k
                if 0 <= a <= 1:
                    c = QColor(255, 69, 58) if failed else QColor(accent)
                    c.setAlphaF((1 - a) ** 2 * 0.85)
                    p.setPen(QPen(c, 2.0))
                    p.setBrush(Qt.BrushStyle.NoBrush)
                    r = 6 + a * 26
                    p.drawEllipse(rp, r, r)

        # Arrow (scaled), with soft shadow and a subtle velocity tilt.
        scale = s.size
        p.save()
        p.translate(point)
        tilt = 0.0 if s.reduced_motion else max(-12.0, min(12.0, self._spring.vx * 0.012))
        p.rotate(tilt)
        p.scale(scale, scale)
        arrow = QPainterPath()
        arrow.moveTo(0, 0)
        for ax, ay in ((1, 20), (5.5, 15), (10.5, 22.5), (13.5, 21), (8.8, 13.5), (16, 12.5)):
            arrow.lineTo(ax, ay)
        arrow.closeSubpath()
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(0, 0, 0, 70))
        p.drawPath(arrow.translated(1.2, 2.0))
        p.setPen(QPen(QColor(255, 255, 255, 245), 1.6))
        p.setBrush(accent)
        p.drawPath(arrow)
        p.restore()

        # Typing indicator: three pulsing dots, never the text.
        if kind == "type":
            for i in range(3):
                phase = 0.5 + 0.5 * math.sin(now * 8 - i * 0.9)
                c = QColor(accent)
                c.setAlphaF(0.35 + 0.6 * phase)
                p.setPen(Qt.PenStyle.NoPen)
                p.setBrush(c)
                p.drawEllipse(QPointF(point.x() + 22 * scale + i * 8, point.y() + 26 * scale), 2.6, 2.6)
        if kind == "scroll":
            c = QColor(accent)
            p.setPen(QPen(c, 2.0))
            for dy in (-14, 14):
                sgn = -1 if dy < 0 else 1
                cx, cy = point.x() - 14, point.y() + 10 + dy
                p.drawLine(QPointF(cx - 5, cy - 3 * sgn), QPointF(cx, cy + 2 * sgn))
                p.drawLine(QPointF(cx, cy + 2 * sgn), QPointF(cx + 5, cy - 3 * sgn))

        # Caption pill (+ optional guidance step line).
        if self._label:
            font = p.font()
            font.setPointSizeF(12.5)
            font.setWeight(QFont.Weight.DemiBold)
            p.setFont(font)
            fm = p.fontMetrics()
            lines = [self._label] + ([self._step] if self._step else [])
            width = min(340, max(fm.horizontalAdvance(t) for t in lines) + 40)
            height = 28 + (18 if self._step else 0)
            x = point.x() + 22 * scale
            if x + width > self.width() - 4:
                x = point.x() - width - 14
            y = min(max(4.0, point.y() + 18 * scale), self.height() - height - 4)
            box = QRectF(max(4.0, x), y, width, height)
            p.setPen(QPen(QColor(255, 255, 255, 40), 1))
            p.setBrush(QColor(28, 28, 30, 232))
            p.drawRoundedRect(box, height / 2 if not self._step else 12, height / 2 if not self._step else 12)
            dot = QColor(accent)
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(dot)
            p.drawEllipse(QPointF(box.x() + 12, box.y() + 14), 3.2, 3.2)
            p.setPen(QColor(245, 245, 247))
            p.drawText(QRectF(box.x() + 21, box.y(), width - 28, 28),
                       Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft,
                       fm.elidedText(self._label, Qt.TextElideMode.ElideRight, int(width - 30)))
            if self._step:
                font.setWeight(QFont.Weight.Normal)
                font.setPointSizeF(11.5)
                p.setFont(font)
                p.setPen(QColor(235, 235, 245, 170))
                p.drawText(QRectF(box.x() + 12, box.y() + 24, width - 20, 18),
                           Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft,
                           p.fontMetrics().elidedText(self._step, Qt.TextElideMode.ElideRight, int(width - 22)))
        p.end()

    def closeEvent(self, event) -> None:
        self._clear()
        super().closeEvent(event)
