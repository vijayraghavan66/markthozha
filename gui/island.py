"""Thozha Island — the ambient notch presence.

A small black shape that grows out of the MacBook notch (or floats at the top
centre / a corner on displays without one).  It only shows *real* state:

* collapsed  – pill hugging the notch, a single status dot, no text
* listening  – grows, bars driven by the live microphone level
* thinking   – a slow sweep while a provider call is actually in flight
* speaking   – bars driven by the real playback level, live response text
* working    – count of actually-running background tasks and current stage
* done       – compact completion line, retracts on its own
* approval   – explains a pending confirmation (decisions stay in the
               existing confirmation gate — this never approves anything)

Expanded on click: transcript of the last exchange, a text composer that
goes through the same ``on_text_command`` path as the main window, and a
button to open the full workspace.  Nothing is simulated: with no level
arriving the bars stay flat; with no task running the working row is absent.

Rendering is event-driven: the animation timer only runs while a shape or
level is moving, so the idle island costs nothing.
"""
from __future__ import annotations

import math
import time

from PyQt6.QtCore import Qt, QTimer, QRectF, pyqtSignal, QPointF
from PyQt6.QtGui import (QColor, QPainter, QPainterPath, QFont, QFontMetrics,
                         QGuiApplication)
from PyQt6.QtWidgets import QWidget, QLineEdit

# ── geometry ────────────────────────────────────────────────────────────────

ACCENT = QColor(255, 179, 64)          # Thozha amber — the one accent colour
TEXT = QColor(245, 245, 247)
TEXT_DIM = QColor(255, 255, 255, 140)
ERR = QColor(255, 105, 97)
OK = QColor(110, 220, 150)

_SIZES = {  # (width, height) of the visible shape per state, in points
    "collapsed": (0, 0),        # resolved from the notch width at runtime
    "listening": (300, 0),
    "thinking": (260, 0),
    "speaking": (360, 0),
    "working": (330, 0),
    "done": (340, 0),
    "approval": (420, 0),
    "offline": (260, 0),
    "expanded": (520, 300),
}
_BAR_COUNT = 9


def notch_geometry():
    """Return (screen_x, screen_w, notch_x, notch_w, notch_h) in Qt points for
    the built-in display, or None when there is no physical notch.

    Read from AppKit's ``auxiliaryTopLeftArea``/``auxiliaryTopRightArea``: the
    gap between them *is* the notch.  No hardcoded model table."""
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


class _Spring:
    """Critically-damped spring, frame-rate independent."""

    def __init__(self, value: float, stiffness: float = 260.0):
        self.value = self.target = float(value)
        self.vel = 0.0
        self.k = stiffness

    def step(self, dt: float) -> bool:
        w = math.sqrt(self.k)
        x = self.value - self.target
        # exact critically-damped solution over dt
        e = math.exp(-w * dt)
        nx = (x + (self.vel + w * x) * dt) * e
        self.vel = (self.vel - w * (self.vel + w * x) * dt) * e
        self.value = self.target + nx
        if abs(nx) < 0.05 and abs(self.vel) < 0.05:
            self.value, self.vel = self.target, 0.0
            return False
        return True


# ── widget ──────────────────────────────────────────────────────────────────

class ThozhaIsland(QWidget):
    """Frameless, always-on-top, non-activating top-of-screen assistant."""

    open_workspace = pyqtSignal()
    submit_text = pyqtSignal(str)
    request_interrupt = pyqtSignal()
    request_mute = pyqtSignal()

    CANVAS_W, CANVAS_H = 560, 340   # fixed window; only the painted shape moves

    def __init__(self, parent=None, *, mode: str = "auto"):
        super().__init__(parent, Qt.WindowType.FramelessWindowHint
                         | Qt.WindowType.WindowStaysOnTopHint
                         | Qt.WindowType.Tool
                         | Qt.WindowType.WindowDoesNotAcceptFocus)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating)
        self.setMouseTracking(True)
        self._mode = mode
        self._notch = notch_geometry() if mode in ("auto", "notch") else None
        self._reduce = reduced_motion()

        self.state = "collapsed"
        self._sticky_state = "collapsed"
        self._expanded = False
        self._hover = False
        self._level = 0.0          # live mic/playback level 0..1 (real only)
        self._level_at = 0.0
        self._bars = [0.0] * _BAR_COUNT
        self._phase = 0.0
        self._line = ""            # the one line of text for the current state
        self._you = ""             # last user utterance (expanded view)
        self._reply = ""           # last assistant reply (expanded view)
        self._tasks: dict[str, dict] = {}
        self._done_until = 0.0
        self._mic_ok = True
        self._muted = False

        nw, nh = self._notch_size()
        self._w = _Spring(nw)
        self._h = _Spring(nh)

        self._timer = QTimer(self)
        self._timer.setInterval(8)        # up to 120 Hz while animating
        self._timer.timeout.connect(self._tick)
        self._last = time.monotonic()

        self._retract = QTimer(self)
        self._retract.setSingleShot(True)
        self._retract.timeout.connect(self._auto_retract)

        self._input = QLineEdit(self)
        self._input.setPlaceholderText("Ask Thozha…")
        self._input.setFrame(False)
        self._input.setStyleSheet(
            "QLineEdit{background:rgba(255,255,255,0.08);color:#f5f5f7;"
            "border:1px solid rgba(255,255,255,0.10);border-radius:10px;"
            "padding:7px 12px;font-size:13px;selection-background-color:#ffb340;}")
        self._input.returnPressed.connect(self._send_input)
        self._input.hide()

        self._place()

    # ── placement ──────────────────────────────────────────────────────────

    def _notch_size(self):
        if self._notch:
            return self._notch[3] + 8, self._notch[4]
        return 128, 30

    def _place(self):
        """Pin the canvas to the top of the target display. Notch mode hugs
        the physical notch; otherwise top-centre of the primary screen, or a
        configured corner."""
        scr = QGuiApplication.primaryScreen()
        g = scr.geometry() if scr else None
        if self._notch:
            sx, sw, nx, nw, _ = self._notch
            cx = nx + nw / 2.0
            x = int(cx - self.CANVAS_W / 2)
            y = 0
        elif g is not None:
            if self._mode in ("top-right", "corner"):
                x, y = g.right() - self.CANVAS_W - 12, g.top() + 30
            elif self._mode == "top-left":
                x, y = g.left() + 12, g.top() + 30
            else:  # floating top-centre island just under the menu bar
                x, y = g.center().x() - self.CANVAS_W // 2, g.top() + 30
        else:
            x, y = 0, 0
        self.setGeometry(x, y, self.CANVAS_W, self.CANVAS_H)
        self._update_mask()

    def showEvent(self, e):
        super().showEvent(e)
        self._native_level()

    def _native_level(self):
        """Float above the menu bar on every Space, and stay click-through
        outside the painted shape (mask)."""
        try:
            import objc
            from AppKit import NSWindowCollectionBehaviorCanJoinAllSpaces as A
            from AppKit import NSWindowCollectionBehaviorStationary as S
            from AppKit import NSWindowCollectionBehaviorFullScreenAuxiliary as F
            view = objc.objc_object(c_void_p=int(self.winId()))
            win = view.window()
            win.setLevel_(25 + 2)            # above NSStatusWindowLevel (25)
            win.setCollectionBehavior_(A | S | F)
            win.setHasShadow_(False)
        except Exception:
            pass

    # ── public, called on the Qt thread ────────────────────────────────────

    def set_state(self, state: str):
        s = (state or "").upper()
        mapping = {"LISTENING": "listening", "THINKING": "thinking",
                   "SPEAKING": "speaking", "SLEEPING": "collapsed",
                   "OFFLINE": "offline", "DISCONNECTED": "offline"}
        new = mapping.get(s)
        if new is None:
            return
        # LISTENING with no voice activity is the resting state: stay small.
        if new == "listening" and self._level < 0.05:
            new = "working" if self._running() else "collapsed"
        self._sticky_state = new
        if self.state not in ("approval", "done") or new in ("speaking",):
            self._go(new)

    def set_level(self, level: float):
        try:
            lv = max(0.0, min(1.0, float(level)))
        except Exception:
            return
        self._level = lv
        self._level_at = time.monotonic()
        if lv > 0.08 and self.state in ("collapsed", "working"):
            self._go("listening")
        self._kick()

    def set_mic(self, available: bool):
        self._mic_ok = bool(available)
        self.update()

    def set_muted(self, muted: bool):
        self._muted = bool(muted)
        self.update()

    def on_log(self, text: str):
        """Lift user/assistant lines out of the existing log stream."""
        head, sep, rest = (text or "").partition(":")
        if not sep:
            return
        h = head.strip().lower()
        rest = rest.strip()
        if h == "you":
            self._you = rest
            self._line = rest
        elif h in ("thozha", "jarvis") or h == getattr(self, "_name_lc", ""):
            self._reply = rest
            self._line = rest
        else:
            return
        self.update()

    def set_name(self, name: str):
        self._name_lc = (name or "thozha").strip().lower()

    def live_transcript(self, who: str, text: str):
        if not text:
            return
        self._line = text
        if who == "you":
            self._you = text
        else:
            self._reply = text
        self.update()

    def on_task_event(self, task_id: str, status: str, title: str, stage: str):
        if not task_id:
            return
        if status in ("done", "failed", "cancelled"):
            t = self._tasks.pop(task_id, {"title": title})
            label = t.get("title") or title or "Task"
            verb = {"done": "Finished", "failed": "Failed",
                    "cancelled": "Cancelled"}[status]
            self._line = f"{verb} · {label}"
            self._done_ok = status == "done"
            self._go("done")
            self._retract.start(4200)
        else:
            row = self._tasks.setdefault(task_id, {})
            row["title"] = title or row.get("title") or "Task"
            row["stage"] = stage or row.get("stage") or status
            row["t0"] = row.get("t0") or time.monotonic()
            if self.state in ("collapsed",):
                self._go("working")
        self.update()

    def show_approval(self, title: str, detail: str):
        self._line = title
        self._approval_detail = detail
        self._go("approval")

    def hide_approval(self):
        if self.state == "approval":
            self._go(self._sticky_state)

    # ── state machine ──────────────────────────────────────────────────────

    def _running(self) -> bool:
        return bool(self._tasks)

    def _auto_retract(self):
        if self.state == "done":
            self._go("working" if self._running() else self._sticky_state
                     if self._sticky_state != "listening" else "collapsed")

    def _go(self, state: str):
        if self._expanded and state != "expanded":
            self.state = state       # keep expanded shell; content updates
            self.update()
            return
        self.state = state
        w, h = self._target_size(state)
        self._w.target, self._h.target = w, h
        if self._reduce:
            self._w.value, self._h.value = w, h
        self._update_mask()
        self._kick()

    def _target_size(self, state: str):
        nw, nh = self._notch_size()
        if self._expanded:
            return _SIZES["expanded"]
        if state == "collapsed":
            return (nw + (24 if self._hover else 0), nh)
        w = _SIZES.get(state, (300, 0))[0]
        return (max(w, nw + 40), nh + (34 if state != "approval" else 52))

    def _kick(self):
        if not self._timer.isActive():
            self._last = time.monotonic()
            self._timer.start()

    def _tick(self):
        now = time.monotonic()
        dt = min(0.05, now - self._last)
        self._last = now
        moving = self._w.step(dt) | self._h.step(dt)
        # levels decay to zero when no audio arrives: never invent motion
        if now - self._level_at > 0.25:
            self._level *= math.exp(-dt * 8)
        active_audio = self.state in ("listening", "speaking")
        for i in range(_BAR_COUNT):
            centre = 1.0 - abs(i - (_BAR_COUNT - 1) / 2) / (_BAR_COUNT / 2)
            target = self._level * (0.35 + 0.65 * centre) if active_audio else 0.0
            self._bars[i] += (target - self._bars[i]) * min(1.0, dt * 18)
        animating_phase = self.state == "thinking" and not self._reduce
        if animating_phase:
            self._phase = (self._phase + dt * 1.4) % 1.0
        self._update_mask()
        self.update()
        if not (moving or animating_phase or self._level > 0.01
                or any(b > 0.01 for b in self._bars)):
            self._timer.stop()        # idle: zero redraws

    def _shape_rect(self) -> QRectF:
        w, h = self._w.value, self._h.value
        return QRectF((self.CANVAS_W - w) / 2.0, 0.0, w, h)

    def _update_mask(self):
        from PyQt6.QtGui import QRegion
        r = self._shape_rect().adjusted(-2, 0, 2, 2).toRect()
        self.setMask(QRegion(r))

    # ── input ──────────────────────────────────────────────────────────────

    def enterEvent(self, e):
        self._hover = True
        if self.state == "collapsed":
            self._go("collapsed")
        super().enterEvent(e)

    def leaveEvent(self, e):
        self._hover = False
        if self.state == "collapsed":
            self._go("collapsed")
        super().leaveEvent(e)

    def mousePressEvent(self, e):
        p = e.position()
        if self._expanded:
            r = self._shape_rect()
            # header buttons
            if self._btn_rect("workspace").contains(p):
                self.open_workspace.emit()
                self._set_expanded(False)
                return
            if self._btn_rect("stop").contains(p):
                self.request_interrupt.emit()
                return
            if self._btn_rect("mute").contains(p):
                self.request_mute.emit()
                return
            if p.y() < 40 and r.contains(p):
                self._set_expanded(False)
            return
        self._set_expanded(True)

    def keyPressEvent(self, e):
        if e.key() == Qt.Key.Key_Escape:
            self._set_expanded(False)
            return
        super().keyPressEvent(e)

    def _set_expanded(self, on: bool):
        self._expanded = bool(on)
        if on:
            self.setWindowFlag(Qt.WindowType.WindowDoesNotAcceptFocus, False)
            self.show()
            self._native_level()
        w, h = self._target_size(self.state)
        self._w.target, self._h.target = w, h
        if self._reduce:
            self._w.value, self._h.value = w, h
        self._kick()
        if on:
            QTimer.singleShot(160 if not self._reduce else 0, self._show_input)
        else:
            self._input.hide()
            self._input.clearFocus()
            self.setWindowFlag(Qt.WindowType.WindowDoesNotAcceptFocus, True)
            self.show()
            self._native_level()
        self._update_mask()

    def _show_input(self):
        if not self._expanded:
            return
        r = self._shape_rect()
        self._input.setGeometry(int(r.left() + 18), int(r.bottom() - 52),
                                int(r.width() - 36), 36)
        self._input.show()
        self.activateWindow()
        self._input.setFocus()

    def _send_input(self):
        text = self._input.text().strip()
        if not text:
            return
        self._input.clear()
        self._you = text
        self._line = text
        self.submit_text.emit(text)
        self.update()

    def _btn_rect(self, which: str) -> QRectF:
        r = self._shape_rect()
        top = (self._notch[4] if self._notch else 8) + 8
        idx = {"workspace": 0, "stop": 1, "mute": 2}[which]
        return QRectF(r.right() - 18 - 30 * (idx + 1) - 6 * idx, top, 30, 26)

    # ── painting ───────────────────────────────────────────────────────────

    def paintEvent(self, _e):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        r = self._shape_rect()
        if r.width() < 2:
            return
        nh = self._notch[4] if self._notch else 0
        rad = 12.0 if r.height() <= (nh + 2) else (22.0 if self._expanded else 18.0)

        # shape: square top edge flush with the bezel, rounded bottom
        path = QPainterPath()
        if self._notch:
            path.moveTo(r.left() - 6, 0)
            path.quadTo(r.left(), 0, r.left(), 6)
            path.lineTo(r.left(), r.bottom() - rad)
            path.quadTo(r.left(), r.bottom(), r.left() + rad, r.bottom())
            path.lineTo(r.right() - rad, r.bottom())
            path.quadTo(r.right(), r.bottom(), r.right(), r.bottom() - rad)
            path.lineTo(r.right(), 6)
            path.quadTo(r.right(), 0, r.right() + 6, 0)
            path.closeSubpath()
        else:
            path.addRoundedRect(r, min(rad, r.height() / 2), min(rad, r.height() / 2))
        p.fillPath(path, QColor(0, 0, 0, 255 if self._notch else 235))
        if not self._notch:
            p.setPen(QColor(255, 255, 255, 28))
            p.drawPath(path)

        content_top = nh if self._notch else 0
        if self._expanded:
            self._paint_expanded(p, r, content_top)
        elif self.state == "collapsed":
            self._paint_dot(p, QPointF(r.right() - 16, r.center().y()))
        else:
            self._paint_row(p, QRectF(r.left() + 16, content_top + 4,
                                      r.width() - 32, r.bottom() - content_top - 8))
        p.end()

    def _status_colour(self) -> QColor:
        if not self._mic_ok or self._muted:
            return ERR
        return {"listening": ACCENT, "speaking": ACCENT, "thinking": TEXT_DIM,
                "working": ACCENT, "approval": ACCENT,
                "offline": ERR, "done": OK}.get(self.state, QColor(255, 255, 255, 90))

    def _paint_dot(self, p: QPainter, c: QPointF):
        if self.state == "collapsed" and not self._tasks and self._mic_ok and not self._muted:
            return            # nothing to say: truly invisible inside the notch
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(self._status_colour())
        p.drawEllipse(c, 3.2, 3.2)

    def _font(self, size: float, weight=QFont.Weight.Medium) -> QFont:
        f = QFont(".AppleSystemUIFont")
        f.setPointSizeF(size)
        f.setWeight(weight)
        return f

    def _paint_bars(self, p: QPainter, rect: QRectF):
        p.setPen(Qt.PenStyle.NoPen)
        bw, gap = 3.0, 3.0
        x0 = rect.left()
        for i, b in enumerate(self._bars):
            h = max(3.0, b * rect.height())
            p.setBrush(ACCENT if self.state == "listening" else TEXT)
            p.drawRoundedRect(QRectF(x0 + i * (bw + gap), rect.center().y() - h / 2,
                                     bw, h), 1.5, 1.5)

    def _paint_row(self, p: QPainter, r: QRectF):
        lead = QRectF(r.left(), r.top(), 54, r.height())
        if self.state in ("listening", "speaking"):
            self._paint_bars(p, QRectF(lead.left(), lead.top() + 6, 54, lead.height() - 12))
        elif self.state == "thinking":
            p.setPen(Qt.PenStyle.NoPen)
            for i in range(3):
                a = 0.35 + 0.65 * max(0.0, math.sin((self._phase - i * 0.18) * math.tau))
                c = QColor(TEXT)
                c.setAlphaF(a if not self._reduce else 0.8)
                p.setBrush(c)
                p.drawEllipse(QPointF(lead.left() + 8 + i * 12, lead.center().y()), 3.2, 3.2)
        else:
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(self._status_colour())
            p.drawEllipse(QPointF(lead.left() + 8, lead.center().y()), 4, 4)

        text = self._row_text()
        p.setFont(self._font(12.5))
        p.setPen(TEXT)
        tr = QRectF(lead.right() + 4, r.top(), r.width() - lead.width() - 4, r.height())
        fm = QFontMetrics(p.font())
        p.drawText(tr, Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft,
                   fm.elidedText(text, Qt.TextElideMode.ElideRight, int(tr.width())))
        if self.state == "approval":
            p.setFont(self._font(11, QFont.Weight.Normal))
            p.setPen(TEXT_DIM)
            hint = "Review in Thozha — nothing has been approved"
            p.drawText(QRectF(tr.left(), tr.bottom() - 18, tr.width(), 16),
                       Qt.AlignmentFlag.AlignLeft, hint)

    def _row_text(self) -> str:
        if not self._mic_ok and self.state == "listening":
            return "Microphone unavailable"
        if self.state == "listening":
            return self._you or "Listening"
        if self.state == "thinking":
            return "Thinking"
        if self.state == "speaking":
            return self._reply or "Speaking"
        if self.state == "working":
            if not self._tasks:
                return "Working"
            first = next(iter(self._tasks.values()))
            n = len(self._tasks)
            more = f"  +{n - 1}" if n > 1 else ""
            mins = int(time.monotonic() - first.get("t0", time.monotonic())) // 60
            el = f" · {mins}m" if mins else ""
            return f"{first.get('title', 'Task')} — {first.get('stage', '')}{el}{more}"
        if self.state == "offline":
            return "Reconnecting…"
        return self._line

    def _paint_expanded(self, p: QPainter, r: QRectF, top: float):
        pad = 20
        y = top + 10
        # header: wordmark + controls
        p.setFont(self._font(13, QFont.Weight.DemiBold))
        p.setPen(TEXT)
        p.drawText(QRectF(r.left() + pad, y, 200, 26), Qt.AlignmentFlag.AlignVCenter, "Thozha")
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(self._status_colour())
        p.drawEllipse(QPointF(r.left() + pad + 62, y + 13), 3.5, 3.5)
        for name, glyph in (("workspace", "⤢"), ("stop", "■"),
                            ("mute", "🎙" if not self._muted else "⊘")):
            br = self._btn_rect(name)
            p.setBrush(QColor(255, 255, 255, 22))
            p.drawRoundedRect(br, 8, 8)
            p.setPen(TEXT)
            p.setFont(self._font(11))
            p.drawText(br, Qt.AlignmentFlag.AlignCenter, glyph)
            p.setPen(Qt.PenStyle.NoPen)
        y += 38
        # last exchange
        body = QRectF(r.left() + pad, y, r.width() - 2 * pad, r.bottom() - y - 64)
        p.setFont(self._font(11, QFont.Weight.Normal))
        p.setPen(TEXT_DIM)
        yy = body.top()
        if self._you:
            p.drawText(QRectF(body.left(), yy, body.width(), 16), Qt.AlignmentFlag.AlignLeft, "You")
            p.setPen(TEXT)
            p.setFont(self._font(12.5, QFont.Weight.Normal))
            rr = QRectF(body.left(), yy + 16, body.width(), 40)
            p.drawText(rr, Qt.TextFlag.TextWordWrap, self._you[:220])
            yy += 60
        if self._reply:
            p.setFont(self._font(11, QFont.Weight.Normal))
            p.setPen(ACCENT)
            p.drawText(QRectF(body.left(), yy, body.width(), 16), Qt.AlignmentFlag.AlignLeft, "Thozha")
            p.setPen(TEXT)
            p.setFont(self._font(12.5, QFont.Weight.Normal))
            p.drawText(QRectF(body.left(), yy + 16, body.width(), body.bottom() - yy - 16),
                       Qt.TextFlag.TextWordWrap, self._reply[:600])
        if self._tasks:
            p.setFont(self._font(11, QFont.Weight.Normal))
            p.setPen(TEXT_DIM)
            first = next(iter(self._tasks.values()))
            p.drawText(QRectF(body.left(), body.bottom() - 4, body.width(), 16),
                       Qt.AlignmentFlag.AlignLeft,
                       f"{len(self._tasks)} running · {first.get('title','')} — {first.get('stage','')}")
