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
from typing import Mapping, Optional

from PyQt6.QtCore import QPoint, QPointF, QRectF, Qt, QTimer, pyqtSignal
from PyQt6.QtGui import QColor, QGuiApplication, QPainter, QPainterPath, QPen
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
_CURSOR_HOLD_SECONDS = 3.5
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


class GhostCursorOverlay(QWidget):
    """A click-through Qt overlay that visualizes observer events only.

    Call ``observe_dispatched`` from the action worker with a ``PointerEvent``
    (or a matching mapping). A queued Qt signal moves all painting to this
    widget's GUI thread. ``mapping_failed`` is emitted instead of drawing when
    the OS/window-system coordinate spaces cannot be matched confidently.
    """

    _incoming = pyqtSignal(object)
    mapping_failed = pyqtSignal(str)

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setObjectName("GhostCursorOverlay")
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
        # Qt tool windows normally disappear when another macOS app is active.
        # The ghost is specifically meant to be seen over that foreground app.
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

        self._screen = None
        self._position: Optional[QPointF] = None
        self._from = QPointF()
        self._to = QPointF()
        self._move_started = 0.0
        self._move_duration = _MOVE_SECONDS
        self._hold = _CURSOR_HOLD_SECONDS
        self._target_rect: Optional[QRectF] = None
        self._guidance = False
        self._last_event = 0.0
        self._label = ""
        self._button = ""
        self._phase = "move"
        self._ripple_started = 0.0
        self._ripple_point = QPointF()
        self._trail: list[tuple[float, float, float]] = []
        self._last_mapping_error = ""
        self._passive_window_id = None

        self._incoming.connect(self._apply_event, Qt.ConnectionType.QueuedConnection)
        self._frame_timer = QTimer(self)
        self._frame_timer.setInterval(16)
        self._frame_timer.timeout.connect(self._tick)

    def observe_dispatched(self, event: PointerEvent | Mapping) -> None:
        """Queue an already-dispatched pointer event from any worker thread."""
        if isinstance(event, Mapping) and event.get("phase") == "clear":
            self._incoming.emit(None)
            return
        if isinstance(event, Mapping) and event.get("phase") in _GUIDANCE_PHASES:
            self.observe_guidance(event)
            return
        try:
            if isinstance(event, PointerEvent):
                record = event
            elif isinstance(event, Mapping):
                record = PointerEvent(
                    phase=str(event.get("phase") or ""),
                    x=int(event["x"]), y=int(event["y"]),
                    delivered=event.get("delivered") is True,
                    label=str(event.get("label") or ""),
                    origin=str(event.get("origin") or ""),
                    button=str(event.get("button") or ""),
                    from_x=(int(event["from_x"]) if event.get("from_x") is not None else None),
                    from_y=(int(event["from_y"]) if event.get("from_y") is not None else None),
                )
            else:
                return
        except (KeyError, TypeError, ValueError, OverflowError):
            return
        if record.phase not in _ALLOWED_PHASES or record.delivered is not True:
            return
        # Labels are a small visual hint, never a text transcript or command.
        record = PointerEvent(record.phase, record.x, record.y, True,
                              record.label[:48], record.origin[:20], record.button[:12],
                              record.from_x, record.from_y)
        self._incoming.emit(record)

    def observe_guidance(self, event: Mapping) -> None:
        """Queue a pointing/highlight event for a verified, NOT activated target."""
        try:
            phase = str(event.get("phase") or "")
            if phase not in _GUIDANCE_PHASES or event.get("observed") is not True:
                return
            if event.get("delivered"):
                return  # guidance never claims dispatched input
            rect = event.get("rect")
            rect_t = None
            if isinstance(rect, (list, tuple)) and len(rect) == 4:
                rect_t = tuple(int(v) for v in rect)
                if rect_t[2] <= 0 or rect_t[3] <= 0 or rect_t[2] > 4000 or rect_t[3] > 4000:
                    rect_t = None
            record = PointerEvent(
                phase=phase, x=int(event["x"]), y=int(event["y"]), delivered=False,
                label=str(event.get("label") or "")[:48], origin="guidance",
                from_x=(int(event["from_x"]) if event.get("from_x") is not None else None),
                from_y=(int(event["from_y"]) if event.get("from_y") is not None else None),
                rect=rect_t, guidance=True)
        except (KeyError, TypeError, ValueError, OverflowError):
            return
        self._incoming.emit(record)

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

    def _clear(self) -> None:
        self._frame_timer.stop()
        self._position = None
        self._screen = None
        self._trail.clear()
        self._ripple_started = 0.0
        self._target_rect = None
        self._guidance = False
        self.hide()
        if self._passive_window_id is not None:
            from core import screenview
            screenview._passive_mac_window_ids.discard(self._passive_window_id)
            self._passive_window_id = None

    def _apply_event(self, event) -> None:
        if event is None:
            self._clear()
            return
        mapped = self._display_mapping(event.x, event.y)
        if mapped is None:
            self._clear()
            message = ("Ghost cursor hidden: this desktop point could not be mapped "
                       "to one Qt display safely.")
            if message != self._last_mapping_error:
                self._last_mapping_error = message
                self.mapping_failed.emit(message)
            return

        self._last_mapping_error = ""
        screen, screen_local = mapped
        geo = screen.geometry()
        if self._screen is not screen or self.geometry() != geo:
            handle = self.windowHandle()
            if handle is not None and handle.screen() is not screen:
                handle.setScreen(screen)
            self.setGeometry(geo)
        widget_origin = self.mapToGlobal(QPoint(0, 0))
        local = map_screen_local_to_widget_local(
            screen_local,
            (geo.x(), geo.y(), geo.width(), geo.height()),
            (widget_origin.x(), widget_origin.y()),
        )
        if local is None:
            self._clear()
            self.mapping_failed.emit("Ghost cursor hidden: the Qt overlay origin could not be mapped safely.")
            return
        # Validate the actual native widget transform before painting. This
        # catches titlebar/safe-area offsets that the monitor-size ratio cannot.
        global_x = widget_origin.x() + local[0]
        global_y = widget_origin.y() + local[1]
        expected_x = geo.x() + screen_local[0]
        expected_y = geo.y() + screen_local[1]
        if (abs(global_x - expected_x) > 1.0 or abs(global_y - expected_y) > 1.0):
            self._clear()
            self.mapping_failed.emit(
                f"Ghost cursor hidden: Qt overlay transform differs by "
                f"{global_x - expected_x:.0f},{global_y - expected_y:.0f} points."
            )
            return
        now = time.monotonic()
        self._trail = [(x, y, t) for x, y, t in self._trail if now - t < 0.45]
        start_mapped = None
        if event.from_x is not None and event.from_y is not None:
            start_mapped = self._display_mapping(event.from_x, event.from_y)
        if start_mapped is not None and start_mapped[0] is screen:
            start_local = map_screen_local_to_widget_local(
                start_mapped[1],
                (geo.x(), geo.y(), geo.width(), geo.height()),
                (widget_origin.x(), widget_origin.y()),
            )
            if start_local is None:
                start_local = local
            self._from = QPointF(*start_local)
            self._position = QPointF(self._from)
        elif self._position is not None and self._screen is screen:
            self._from = QPointF(self._position)
            self._trail.append((self._position.x(), self._position.y(), now))
            self._position = QPointF(self._from)
        else:
            self._from = QPointF(*local)
            self._position = QPointF(*local)
            self._trail.clear()
        self._to = QPointF(*local)
        self._guidance = bool(event.guidance)
        self._hold = _GUIDANCE_HOLD_SECONDS if event.guidance else _CURSOR_HOLD_SECONDS
        self._target_rect = None
        if event.rect is not None:
            rx, ry, rw, rh = event.rect
            # The rect is in the same desktop space as (x, y); translate by the
            # already-validated point offset.
            self._target_rect = QRectF(local[0] - (event.x - rx), local[1] - (event.y - ry), rw, rh)
        self._screen = screen
        self._move_started = now
        self._last_event = now
        action = _ACTION_NAMES.get(event.phase, "Point")
        # Never show typed contents or an editable control's value.
        target = "" if event.phase == "type" else " ".join(event.label.split())
        self._label = f"{action} · {target}" if target else action
        self._button = event.button
        self._phase = event.phase
        if event.phase in {"click", "right_click", "double_click", "down", "up", "scroll", "type"}:
            self._ripple_started = now
            self._ripple_point = QPointF(*local)

        if not self.isVisible():
            self.show()
            self._register_passive_window()
        if not self._frame_timer.isActive():
            self._frame_timer.start()
        self.update()

    def _tick(self) -> None:
        now = time.monotonic()
        progress = min(1.0, max(0.0, (now - self._move_started) / self._move_duration))
        eased = 1.0 - (1.0 - progress) ** 3
        self._position = QPointF(
            self._from.x() + (self._to.x() - self._from.x()) * eased,
            self._from.y() + (self._to.y() - self._from.y()) * eased,
        )
        self._trail = [(x, y, t) for x, y, t in self._trail if now - t < 0.45]
        if now - self._last_event > self._hold:
            self._clear()
        else:
            self.update()

    def paintEvent(self, _event) -> None:
        if self._position is None:
            return
        now = time.monotonic()
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)

        for x, y, born in self._trail:
            age = max(0.0, min(1.0, (now - born) / 0.45))
            color = QColor(145, 170, 255)
            color.setAlphaF((1.0 - age) * 0.30)
            p.setPen(QPen(color, max(1.0, 4.0 * (1.0 - age))))
            p.drawLine(QPointF(x, y), self._position)

        point = self._position
        if self._target_rect is not None:
            arrived = (now - self._move_started) >= self._move_duration * 0.8
            pulse = 0.5 + 0.5 * math.sin((now - self._move_started) * 5.0)
            glow = QColor(255, 196, 64)
            glow.setAlphaF((0.55 + 0.35 * pulse) if arrived else 0.25)
            p.setPen(QPen(glow, 3.0))
            fill = QColor(255, 196, 64)
            fill.setAlphaF(0.10 + 0.08 * pulse if arrived else 0.04)
            p.setBrush(fill)
            p.drawRoundedRect(self._target_rect.adjusted(-5, -4, 5, 4), 7, 7)
        if now - self._ripple_started < 0.65:
            age = (now - self._ripple_started) / 0.65
            ripple = QColor(170, 190, 255)
            ripple.setAlphaF((1.0 - age) * 0.72)
            p.setPen(QPen(ripple, 1.5))
            p.setBrush(Qt.BrushStyle.NoBrush)
            radius = 8.0 + age * 18.0
            p.drawEllipse(self._ripple_point, radius, radius)

        # A modest halo plus a compact arrow. The real system cursor remains
        # owned and moved by screenact; this shape never injects input.
        halo = QColor(145, 170, 255, 58)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(halo)
        p.drawEllipse(point, 15, 15)
        arrow = QPainterPath()
        arrow.moveTo(point)
        arrow.lineTo(QPointF(point.x() + 1, point.y() + 19))
        arrow.lineTo(QPointF(point.x() + 5, point.y() + 14))
        arrow.lineTo(QPointF(point.x() + 10, point.y() + 21))
        arrow.lineTo(QPointF(point.x() + 13, point.y() + 19))
        arrow.lineTo(QPointF(point.x() + 8, point.y() + 12))
        arrow.lineTo(QPointF(point.x() + 15, point.y() + 11))
        arrow.closeSubpath()
        p.setPen(QPen(QColor(250, 251, 255, 220), 1.2))
        p.setBrush(QColor(119, 146, 233, 230))
        p.drawPath(arrow)

        if self._label:
            label = self._label[:48]
            width = min(236, max(1, self.width() - 8))
            x = point.x() + 20 if point.x() + 20 + width <= self.width() else point.x() - width - 12
            y = min(max(0.0, point.y() + 2), max(0, self.height() - 26))
            box = QRectF(max(0.0, x), y, width, 26)
            label = p.fontMetrics().elidedText(label, Qt.TextElideMode.ElideRight, max(0, width - 17))
            p.setPen(QPen(QColor(255, 255, 255, 35), 1))
            p.setBrush(QColor(24, 27, 35, 220))
            p.drawRoundedRect(box, 8, 8)
            p.setPen(QColor(238, 241, 248, 235))
            p.drawText(box.adjusted(9, 0, -8, 0),
                       Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft, label)
        p.end()

    def closeEvent(self, event) -> None:
        self._clear()
        super().closeEvent(event)
