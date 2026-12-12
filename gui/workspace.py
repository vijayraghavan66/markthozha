"""Thozha workspace — the full window, replacing the Mark dashboard.

Layout: a quiet navigation sidebar (Home · Conversations · Tasks · Learning ·
Memory · Settings) and one content area.  Conversation is a real chat:
streaming bubbles, Markdown, collapsible activity, a multiline composer with
file drop.  Every value shown comes from the existing runtime (log/transcript
signals, task engine, workflow store, memory store) — nothing simulated.

The legacy dashboard stays underneath as a recovery interface
(config ``"workspace_ui": "legacy"`` or Settings → Classic dashboard).
"""
from __future__ import annotations

import math
import time
from datetime import datetime

from PyQt6.QtCore import Qt, QTimer, QRectF, QPointF, pyqtSignal, QSize
from PyQt6.QtGui import QColor, QPainter, QPen, QFont, QTextOption, QKeyEvent
from PyQt6.QtWidgets import (
    QFrame, QGridLayout, QHBoxLayout, QLabel, QLineEdit, QListWidget, QListWidgetItem,
    QPlainTextEdit, QPushButton,
    QScrollArea, QSizePolicy, QStackedWidget, QVBoxLayout, QWidget,
)

from gui import design as D

ACTIVE = ("running", "waiting_children", "waiting_dependency", "waiting_quota",
          "queued", "scheduled")


def _css(P: D.Palette) -> str:
    return f"""
    QWidget#ws {{ background:{P.bg}; }}
    QWidget#sidebar {{ background:{P.sidebar}; border-right:1px solid {P.hair}; }}
    QLabel {{ color:{P.text}; background:transparent; }}
    QLabel[role="muted"] {{ color:{P.text2}; }}
    QLabel[role="faint"] {{ color:{P.text3}; }}
    QLabel[role="eyebrow"] {{ color:{P.text3}; }}
    QScrollArea, QScrollArea > QWidget > QWidget {{ background:transparent; border:none; }}
    QScrollBar:vertical {{ background:transparent; width:10px; margin:2px; }}
    QScrollBar::handle:vertical {{ background:{P.hair}; border-radius:3px; min-height:30px; }}
    QScrollBar::handle:vertical:hover {{ background:{P.text3}; }}
    QScrollBar::add-line, QScrollBar::sub-line, QScrollBar::add-page, QScrollBar::sub-page {{ height:0; background:none; }}
    QPushButton#nav {{ text-align:left; padding:0 12px; border:none; border-radius:8px;
        color:{P.text2}; background:transparent; font-size:13.5px; min-height:32px; }}
    QPushButton#nav:hover {{ background:{P.surface_hi}; color:{P.text}; }}
    QPushButton#nav:checked {{ background:{P.surface_hi}; color:{P.text}; font-weight:600; }}
    QPushButton#btn {{ border:1px solid {P.hair}; border-radius:8px; padding:0 14px;
        min-height:30px; color:{P.text}; background:{P.surface}; font-size:13px; }}
    QPushButton#btn:hover {{ background:{P.surface_hi}; }}
    QPushButton#primary {{ border:none; border-radius:8px; padding:0 14px; min-height:30px;
        color:{P.accent_text}; background:{P.accent}; font-size:13px; font-weight:600; }}
    QPushButton#ghost {{ border:none; border-radius:8px; padding:0 10px; min-height:28px;
        color:{P.text2}; background:transparent; font-size:12.5px; }}
    QPushButton#ghost:hover {{ color:{P.text}; background:{P.surface_hi}; }}
    QPushButton#round {{ border:none; border-radius:17px; min-width:34px; max-width:34px;
        min-height:34px; max-height:34px; color:{P.text2}; background:transparent; font-size:11px; font-weight:600; }}
    QPushButton#round:hover {{ background:{P.surface_hi}; color:{P.text}; }}
    QPushButton#send {{ border:none; border-radius:17px; min-width:34px; max-width:34px;
        min-height:34px; max-height:34px; color:{P.accent_text}; background:{P.accent};
        font-size:15px; font-weight:700; }}
    QPushButton#send:disabled {{ background:{P.surface_hi}; color:{P.text3}; }}
    QFrame#card {{ background:{P.surface}; border:1px solid {P.hair}; border-radius:12px; }}
    QFrame#card:hover {{ border-color:{P.text3}; }}
    QFrame#composer {{ background:{P.field}; border:1px solid {P.hair}; border-radius:20px; }}
    QFrame#bubble_user {{ background:{P.user_bubble}; border-radius:16px; }}
    QFrame#sep {{ background:{P.hair}; max-height:1px; min-height:1px; border:none; }}
    QPlainTextEdit#composer_edit {{ background:transparent; border:none; color:{P.text};
        font-size:14px; selection-background-color:{P.accent}; }}
    QLineEdit#search {{ background:{P.field}; border:1px solid {P.hair}; border-radius:8px;
        padding:0 10px; min-height:30px; color:{P.text}; font-size:13px; }}
    QLineEdit#search:focus {{ border-color:{P.accent}; }}
    QWidget#rail {{ border-right:1px solid {P.hair}; }}
    QListWidget#convlist {{ background:transparent; border:none; outline:none; }}
    QListWidget#convlist::item {{ padding:7px 8px; border-radius:7px; color:{P.text}; }}
    QListWidget#convlist::item:selected {{ background:{P.field}; }}
    """


def _label(text: str, role: str = "body", prop: str | None = None, wrap=False) -> QLabel:
    l = QLabel(text)
    l.setFont(D.font(role))
    if prop:
        l.setProperty("role", prop)
    l.setWordWrap(wrap)
    return l


def _button(text: str, kind: str = "btn", slot=None, tip: str = "") -> QPushButton:
    b = QPushButton(text)
    b.setObjectName(kind)
    b.setCursor(Qt.CursorShape.PointingHandCursor)
    if tip:
        b.setToolTip(tip)
    if slot:
        b.clicked.connect(slot)
    return b


def _sep() -> QFrame:
    f = QFrame()
    f.setObjectName("sep")
    return f


def _clear(lay):
    while lay.count():
        it = lay.takeAt(0)
        w = it.widget()
        if w is not None:
            w.deleteLater()
        elif it.layout() is not None:
            _clear(it.layout())


# ── identity ───────────────────────────────────────────────────────────────

def _assistant_display_name() -> str:
    try:
        from core.identity import assistant_name
        return assistant_name()
    except Exception:
        return "Thozha"


class Seed(QWidget):
    """Thozha's mark, shared with the island: amber core in a ring.  The ring
    swells only with the real audio level and sweeps only while the runtime
    reports thinking/working."""

    def __init__(self, size=28, parent=None):
        super().__init__(parent)
        self.setFixedSize(size, size)
        self._level = 0.0
        self._state = "idle"
        self._phase = 0.0
        self._t = QTimer(self)
        self._t.setInterval(16)
        self._t.timeout.connect(self._tick)

    def set_state(self, s: str):
        self._state = s
        self._wake()

    def set_level(self, lv: float):
        self._level = max(self._level, float(lv))
        self._wake()

    def _wake(self):
        if not self._t.isActive():
            self._t.start()

    def _tick(self):
        self._level *= 0.86
        busy = self._state in ("thinking", "working")
        if busy:
            self._phase = (self._phase + 0.016 * 1.2) % 1.0
        self.update()
        if not busy and self._level < 0.01:
            self._level = 0.0
            self._t.stop()

    def paintEvent(self, _):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        s = self.width() / 28.0
        c = QPointF(self.width() / 2, self.height() / 2)
        acc = QColor(D.ACCENT_HEX)
        err = self._state in ("offline", "muted")
        core_c = QColor("#FF6961") if err else acc
        ring = (8.5 + 3.5 * min(1.0, self._level * 1.6)) * s
        halo = QColor(acc)
        halo.setAlphaF(0.10 + 0.28 * min(1.0, self._level * 1.6))
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(halo)
        p.drawEllipse(c, ring + 2.5 * s, ring + 2.5 * s)
        pen = QPen(QColor(acc.red(), acc.green(), acc.blue(), 160), 1.5 * s)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        p.setPen(pen)
        p.setBrush(Qt.BrushStyle.NoBrush)
        box = QRectF(c.x() - ring, c.y() - ring, 2 * ring, 2 * ring)
        if self._state in ("thinking", "working"):
            p.drawArc(box, int(-self._phase * 5760), 100 * 16)
        else:
            p.drawEllipse(box)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(core_c)
        p.drawEllipse(c, 4.4 * s, 4.4 * s)
        p.end()


# ── conversation ───────────────────────────────────────────────────────────

class Bubble(QFrame):
    def __init__(self, role: str, text: str, P: D.Palette, streaming=False):
        super().__init__()
        self.role = role
        self._P = P
        lay = QHBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        self.body = QLabel()
        self.body.setWordWrap(True)
        self.body.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse
                                          | Qt.TextInteractionFlag.LinksAccessibleByMouse)
        self.body.setOpenExternalLinks(True)
        self.body.setFont(D.font("body"))
        self.body.setSizePolicy(QSizePolicy.Policy.Preferred, QSizePolicy.Policy.Minimum)
        if role == "you":
            box = QFrame()
            box.setObjectName("bubble_user")
            bl = QVBoxLayout(box)
            bl.setContentsMargins(14, 9, 14, 9)
            self.body.setStyleSheet(f"color:{P.user_text};")
            bl.addWidget(self.body)
            box.setMaximumWidth(560)
            fm = self.body.fontMetrics()
            want = min(532, fm.horizontalAdvance(text) + 4)
            self.body.setMinimumWidth(max(40, want))
            lay.addStretch(1)
            lay.addWidget(box)
        else:
            col = QVBoxLayout()
            col.setSpacing(4)
            head = QHBoxLayout()
            head.setSpacing(8)
            head.addWidget(Seed(16))
            head.addWidget(_label(_assistant_display_name(), "caption", "muted"))
            head.addStretch(1)
            self._copy = _button("Copy", "ghost", self._copy_text)
            self._copy.setStyleSheet(f"color:{P.text3}; font-size:11.5px;")
            self._copy.setVisible(False)
            head.addWidget(self._copy)
            col.addLayout(head)
            self.body.setTextFormat(Qt.TextFormat.MarkdownText)
            self.body.setMaximumWidth(720)
            col.addWidget(self.body)
            lay.addLayout(col, 1)
        self.set_text(text, streaming)

    def set_text(self, text: str, streaming=False):
        self._text = text
        self.body.setText(text + (" ▍" if streaming and self.role != "you" else ""))
        if hasattr(self, "_copy"):
            self._copy.setVisible(not streaming and bool(text))

    def _copy_text(self):
        from PyQt6.QtWidgets import QApplication
        QApplication.clipboard().setText(self._text)
        self._copy.setText("Copied")
        QTimer.singleShot(1200, lambda: self._copy.setText("Copy"))


class ActivityRow(QFrame):
    """Collapsible run of system/tool lines between messages — diagnostics
    stay one click away instead of dominating the conversation."""

    def __init__(self, P: D.Palette):
        super().__init__()
        self._lines: list[str] = []
        lay = QVBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(4)
        self._toggle = _button("", "ghost", self._flip)
        self._toggle.setStyleSheet("text-align:left;")
        lay.addWidget(self._toggle, 0, Qt.AlignmentFlag.AlignLeft)
        self._detail = QLabel()
        self._detail.setFont(D.mono(11.5))
        self._detail.setWordWrap(True)
        self._detail.setProperty("role", "muted")
        self._detail.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        self._detail.setStyleSheet(f"padding:8px 12px; background:{P.surface};"
                                   f"border:1px solid {P.hair}; border-radius:10px;")
        self._detail.hide()
        lay.addWidget(self._detail)
        self._open = False

    def add(self, line: str):
        self._lines.append(line)
        n = len(self._lines)
        last = line if len(line) < 70 else line[:67] + "…"
        self._toggle.setText(("▾ " if self._open else "▸ ") +
                             (f"{n} steps  ·  {last}" if n > 1 else last))
        self._detail.setText("\n".join(self._lines[-60:]))

    def _flip(self):
        self._open = not self._open
        self._detail.setVisible(self._open)
        self.add(self._lines.pop()) if self._lines else None


class Composer(QFrame):
    submitted = pyqtSignal(str)
    file_dropped = pyqtSignal(str)

    def __init__(self, P: D.Palette):
        super().__init__()
        self.setObjectName("composer")
        self.setAcceptDrops(True)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(16, 6, 6, 6)
        lay.setSpacing(4)
        self.edit = QPlainTextEdit()
        self.edit.setObjectName("composer_edit")
        self.edit.setPlaceholderText("Message Thozha")
        self.edit.setWordWrapMode(QTextOption.WrapMode.WrapAtWordBoundaryOrAnywhere)
        self.edit.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.edit.setFixedHeight(28)
        self.edit.textChanged.connect(self._grow)
        self.edit.installEventFilter(self)
        lay.addWidget(self.edit, 1, Qt.AlignmentFlag.AlignVCenter)
        self.mic = _button("Mic", "round", tip="Mute / unmute microphone  (F4)")
        self.stop = _button("■", "round", tip="Interrupt  (Esc)")
        self.send = _button("↑", "send", self._submit, "Send")
        for b in (self.mic, self.stop, self.send):
            lay.addWidget(b, 0, Qt.AlignmentFlag.AlignBottom)
        self._grow()

    def _grow(self):
        doc_h = self.edit.document().size().height() * QFontMetricsHeight(self.edit)
        h = int(max(28, min(160, doc_h + 8)))
        self.edit.setFixedHeight(h)
        self.send.setEnabled(bool(self.edit.toPlainText().strip()))

    def eventFilter(self, obj, ev):
        if obj is self.edit and isinstance(ev, QKeyEvent) and ev.type() == ev.Type.KeyPress:
            if ev.key() in (Qt.Key.Key_Return, Qt.Key.Key_Enter) and \
                    not ev.modifiers() & Qt.KeyboardModifier.ShiftModifier:
                self._submit()
                return True
        return False

    def _submit(self):
        t = self.edit.toPlainText().strip()
        if t:
            self.edit.clear()
            self.submitted.emit(t)

    def dragEnterEvent(self, e):
        if e.mimeData().hasUrls():
            e.acceptProposedAction()

    def dropEvent(self, e):
        for u in e.mimeData().urls():
            if u.isLocalFile():
                self.file_dropped.emit(u.toLocalFile())


def QFontMetricsHeight(edit: QPlainTextEdit) -> float:
    from PyQt6.QtGui import QFontMetricsF
    return QFontMetricsF(edit.font()).lineSpacing()


class ConversationRail(QWidget):
    """Conversation list: search, new, switch, rename, archive, delete, restore."""

    def __init__(self, ws: "Workspace"):
        super().__init__()
        self.ws = ws
        self.setObjectName("rail")
        self.setFixedWidth(232)
        lay = QVBoxLayout(self)
        lay.setContentsMargins(12, 20, 8, 12)
        lay.setSpacing(8)
        top = QHBoxLayout()
        top.addWidget(_label("Chats", "section"))
        top.addStretch(1)
        self.new_btn = _button("New", "btn", lambda: ws.new_conversation(), "Start a new chat")
        top.addWidget(self.new_btn)
        lay.addLayout(top)
        self.search = QLineEdit()
        self.search.setObjectName("search")
        self.search.setPlaceholderText("Search chats")
        self.search.textChanged.connect(lambda _t: self.refresh())
        lay.addWidget(self.search)
        self.view = QListWidget()
        self.view.setObjectName("convlist")
        self.view.itemClicked.connect(self._clicked)
        self.view.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.view.customContextMenuRequested.connect(self._menu)
        # Titles elide instead of scrolling sideways.
        self.view.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.view.setTextElideMode(Qt.TextElideMode.ElideRight)
        self.view.setWordWrap(False)
        self.view.setUniformItemSizes(True)
        lay.addWidget(self.view, 1)
        bottom = QHBoxLayout()
        self.show_archived = _button("Archived", "btn", self._toggle_archived,
                                     "Show archived chats")
        self.show_archived.setCheckable(True)
        bottom.addWidget(self.show_archived)
        self.cleanup_btn = _button("Clean up…", "btn", self._cleanup,
                                   "Review and archive noise conversations")
        bottom.addWidget(self.cleanup_btn)
        lay.addLayout(bottom)

    def _cleanup(self):
        """Review noise-looking chats and archive them (reversible, no deletion)."""
        from PyQt6.QtWidgets import QMessageBox
        from memory.conversations import store
        st = store()
        cands = st.cleanup_candidates()
        if not cands:
            QMessageBox.information(self, "Clean up", "No noise conversations found.")
            return
        sample = "\n".join(f"• {c['title'][:40]} ({c['reason']})" for c in cands[:12])
        more = f"\n…and {len(cands) - 12} more" if len(cands) > 12 else ""
        if QMessageBox.question(
                self, "Archive noise conversations",
                f"Archive {len(cands)} conversations that look like mis-heard noise?\n"
                f"They can be restored from Archived; nothing is deleted.\n\n{sample}{more}"
        ) == QMessageBox.StandardButton.Yes:
            st.archive_many([c["id"] for c in cands])
            self.refresh()

    def _toggle_archived(self):
        self.refresh()

    def refresh(self):
        try:
            from memory.conversations import store
            st = store()
            active = st.active()
            rows = st.list(archived=self.show_archived.isChecked(), query=self.search.text())
        except Exception:
            return
        self.view.clear()
        for r in rows:
            it = QListWidgetItem(("● " if r["id"] == active else "") + (r.get("title") or "Conversation"))
            it.setData(Qt.ItemDataRole.UserRole, r["id"])
            it.setToolTip(r.get("title") or "")
            it.setSizeHint(QSize(0, 30))
            self.view.addItem(it)

    def _clicked(self, item):
        cid = item.data(Qt.ItemDataRole.UserRole)
        if self.show_archived.isChecked():
            from memory.conversations import store
            store().archive(cid, False)
            self.show_archived.setChecked(False)
        self.ws.switch_conversation(cid)

    def _menu(self, pos):
        item = self.view.itemAt(pos)
        if item is None:
            return
        cid = item.data(Qt.ItemDataRole.UserRole)
        from PyQt6.QtWidgets import QInputDialog, QMenu, QMessageBox
        from memory.conversations import store
        m = QMenu(self)
        a_ren = m.addAction("Rename…")
        a_arc = m.addAction("Restore" if self.show_archived.isChecked() else "Archive")
        a_del = m.addAction("Delete…")
        act = m.exec(self.view.mapToGlobal(pos))
        if act is a_ren:
            cur = (store().get(cid) or {}).get("title", "")
            text, ok = QInputDialog.getText(self, "Rename chat", "Title", text=cur)
            if ok and text.strip():
                store().rename(cid, text)
        elif act is a_arc:
            store().archive(cid, not self.show_archived.isChecked())
        elif act is a_del:
            if QMessageBox.question(self, "Delete chat",
                                    "Delete this chat and all of its messages? This cannot be undone."
                                    ) == QMessageBox.StandardButton.Yes:
                store().delete(cid)
        self.ws.after_conversation_change()


class ConversationPage(QWidget):
    def __init__(self, ws: "Workspace"):
        super().__init__()
        self.ws = ws
        P = ws.P
        frame = QHBoxLayout(self)
        frame.setContentsMargins(0, 0, 0, 0)
        frame.setSpacing(0)
        self.rail = ConversationRail(ws)
        frame.addWidget(self.rail)
        main = QWidget()
        frame.addWidget(main, 1)
        outer = QVBoxLayout(main)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.setSpacing(0)
        self.scroll = QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        holder = QWidget()
        self.col = QVBoxLayout(holder)
        self.col.setContentsMargins(0, 24, 0, 24)
        self.col.setSpacing(18)
        center = QHBoxLayout()
        self._thread = QWidget()
        self._thread.setMaximumWidth(780)
        self.list = QVBoxLayout(self._thread)
        self.list.setContentsMargins(32, 0, 32, 0)
        self.list.setSpacing(18)
        self._empty = QWidget()
        el = QVBoxLayout(self._empty)
        el.setContentsMargins(0, 80, 0, 0)
        el.setSpacing(8)
        el.addWidget(Seed(44), 0, Qt.AlignmentFlag.AlignHCenter)
        t = _label("What can I do for you?", "display")
        t.setAlignment(Qt.AlignmentFlag.AlignHCenter)
        el.addWidget(t)
        s = _label("Talk naturally, or type below. Thozha can open things, find\n"
                   "controls, point you to them and run work in the background.",
                   "body", "muted")
        s.setAlignment(Qt.AlignmentFlag.AlignHCenter)
        el.addWidget(s)
        self.list.addWidget(self._empty)
        self.list.setAlignment(Qt.AlignmentFlag.AlignTop)
        center.addStretch(1)
        center.addWidget(self._thread, 100)
        center.addStretch(1)
        self.col.addLayout(center)
        self.scroll.setWidget(holder)
        outer.addWidget(self.scroll, 1)

        dock = QWidget()
        dl = QHBoxLayout(dock)
        dl.setContentsMargins(32, 8, 32, 20)
        dl.addStretch(1)
        self.composer = Composer(P)
        self.composer.setMaximumWidth(716)
        dl.addWidget(self.composer, 100)
        dl.addStretch(1)
        outer.addWidget(dock)

        self._live: dict[str, Bubble] = {}
        self._activity: ActivityRow | None = None
        self._stick = True
        sb = self.scroll.verticalScrollBar()
        sb.valueChanged.connect(lambda v: setattr(self, "_stick", v >= sb.maximum() - 40))
        sb.rangeChanged.connect(lambda *_: self._stick and QTimer.singleShot(0, self._to_end))
        self._last: QWidget | None = None

    def _to_end(self):
        # Scroll to the real end of the thread (wrapped labels can over-report
        # their height, so the scrollbar maximum is not trustworthy).
        if self._last is None:
            return
        self.scroll.ensureWidgetVisible(self._last, 0, 24)

    def _insert(self, w: QWidget):
        self._empty.hide()
        self.list.addWidget(w)
        self._last = w

    def message(self, role: str, text: str, final=True):
        b = self._live.pop(role, None) if final else self._live.get(role)
        if b is None:
            b = Bubble(role, text, self.ws.P, streaming=not final)
            self._insert(b)
            if not final:
                self._live[role] = b
        else:
            b.set_text(text, streaming=not final)
        self._activity = None

    def activity(self, line: str):
        if self._activity is None:
            self._activity = ActivityRow(self.ws.P)
            self._insert(self._activity)
        self._activity.add(line)

    def reset(self):
        """Empty the thread (conversation switch) without rebuilding the page."""
        while self.list.count() > 1:
            item = self.list.takeAt(1)
            w = item.widget()
            if w is not None:
                w.deleteLater()
        self._live.clear()
        self._activity = None
        self._last = None
        self._empty.show()

    def load_history(self, rows: list[dict]):
        for r in rows:
            self.message("you" if r.get("role") == "user" else "thozha", r.get("text", ""))
        self._activity = None


# ── tasks ──────────────────────────────────────────────────────────────────

class TasksPage(QWidget):
    def __init__(self, ws: "Workspace"):
        super().__init__()
        self.ws = ws
        lay = QHBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(0)
        left = QWidget()
        left.setFixedWidth(340)
        ll = QVBoxLayout(left)
        ll.setContentsMargins(24, 24, 12, 24)
        ll.setSpacing(10)
        ll.addWidget(_label("Tasks", "display"))
        ll.addWidget(_label("Background work and the agents doing it.", "small", "muted"))
        sc = QScrollArea()
        sc.setWidgetResizable(True)
        inner = QWidget()
        self.rows = QVBoxLayout(inner)
        self.rows.setContentsMargins(0, 8, 0, 0)
        self.rows.setSpacing(6)
        sc.setWidget(inner)
        ll.addWidget(sc, 1)
        lay.addWidget(left)
        lay.addWidget(_vsep(ws.P))
        right = QScrollArea()
        right.setWidgetResizable(True)
        self.detail_w = QWidget()
        self.detail = QVBoxLayout(self.detail_w)
        self.detail.setContentsMargins(32, 28, 32, 28)
        self.detail.setSpacing(10)
        right.setWidget(self.detail_w)
        lay.addWidget(right, 1)
        self._sel: str | None = None
        self._sig = None

    def _engine(self):
        try:
            from core.tasks import desktop
            return desktop.engine()
        except Exception:
            return None

    def refresh(self):
        eng = self._engine()
        tasks = eng.list(40) if eng else []
        roots = [t for t in tasks if not t.get("parent_task_id")]
        sig = tuple((t["id"], t.get("status"), len(t.get("events") or [])) for t in tasks)
        if sig == self._sig:
            self._tick_elapsed()
            return
        self._sig = sig
        _clear(self.rows)
        active = [t for t in roots if t.get("status") in ACTIVE]
        hist = [t for t in roots if t.get("status") not in ACTIVE]
        self.rows.addWidget(_label("ACTIVE" if active else "NOTHING RUNNING", "eyebrow", "eyebrow"))
        for t in active:
            self.rows.addWidget(self._row(t))
        if hist:
            self.rows.addSpacing(10)
            self.rows.addWidget(_label("HISTORY", "eyebrow", "eyebrow"))
            for t in hist[:20]:
                self.rows.addWidget(self._row(t))
        self.rows.addStretch(1)
        if self._sel is None and roots:
            self._sel = (active or roots)[0]["id"]
        self.show_task(self._sel)

    def _tick_elapsed(self):
        pass

    def _row(self, t: dict) -> QWidget:
        P = self.ws.P
        f = QFrame()
        f.setObjectName("card")
        f.setCursor(Qt.CursorShape.PointingHandCursor)
        h = QHBoxLayout(f)
        h.setContentsMargins(12, 10, 12, 10)
        h.setSpacing(10)
        st = t.get("status", "")
        dot = QLabel("●")
        dot.setStyleSheet(f"color:{_status_col(st, P)}; font-size:10px;")
        h.addWidget(dot, 0, Qt.AlignmentFlag.AlignTop)
        col = QVBoxLayout()
        col.setSpacing(2)
        title = _label(t.get("title") or t["id"], "body_m", wrap=True)
        col.addWidget(title)
        kids = len(t.get("children") or [])
        meta = _status_word(st) + (f"  ·  {kids} agents" if kids else "") + \
            f"  ·  {t.get('used', {}).get('seconds', 0) / 60:.1f} min"
        col.addWidget(_label(meta, "caption", "muted"))
        h.addLayout(col, 1)
        f.mousePressEvent = lambda _e, tid=t["id"]: self.show_task(tid)
        return f

    def show_task(self, tid: str | None):
        self._sel = tid
        _clear(self.detail)
        eng = self._engine()
        t = eng.get(tid) if (eng and tid) else None
        P = self.ws.P
        if not t:
            self.detail.addWidget(_label("No task selected", "title", "muted"))
            self.detail.addWidget(_label("Ask Thozha to research, build or check something in the "
                                         "background — it will appear here while you keep talking.",
                                         "body", "faint", wrap=True))
            self.detail.addStretch(1)
            return
        st = t.get("status", "")
        self.detail.addWidget(_label(_status_word(st).upper(), "eyebrow", "eyebrow"))
        self.detail.addWidget(_label(t.get("title") or tid, "display", wrap=True))
        u = t.get("used", {})
        self.detail.addWidget(_label(
            f"{u.get('seconds', 0) / 60:.1f} of {t.get('budget', {}).get('minutes', '?')} min  ·  "
            f"{u.get('rounds', 0)} rounds", "small", "muted"))
        if st in ACTIVE:
            row = QHBoxLayout()
            row.addWidget(_button("Cancel task", "btn", lambda: (eng.cancel(tid), self.refresh())))
            row.addStretch(1)
            self.detail.addLayout(row)
        if t.get("error"):
            e = _label(str(t["error"]), "body", wrap=True)
            e.setStyleSheet(f"color:{P.err};")
            self.detail.addWidget(e)
        if st == "done" and t.get("result"):
            self.detail.addSpacing(6)
            self.detail.addWidget(_label("RESULT", "eyebrow", "eyebrow"))
            r = QLabel(str(t["result"]).strip()[:6000])
            r.setTextFormat(Qt.TextFormat.MarkdownText)
            r.setWordWrap(True)
            r.setFont(D.font("body"))
            r.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
            self.detail.addWidget(r)
            if t.get("report"):
                self.detail.addWidget(_label(f"Report: {t['report']}", "small", "muted", wrap=True))
        kids = [eng.get(c) for c in (t.get("children") or [])]
        kids = [k for k in kids if k]
        if kids:
            self.detail.addSpacing(6)
            self.detail.addWidget(_label("AGENTS", "eyebrow", "eyebrow"))
            for k in kids:
                f = QFrame()
                f.setObjectName("card")
                v = QVBoxLayout(f)
                v.setContentsMargins(14, 10, 14, 10)
                v.setSpacing(3)
                v.addWidget(_label(f"{str(k.get('agent') or 'agent').capitalize()}  ·  "
                                   f"{_status_word(k.get('status', ''))}", "body_m"))
                v.addWidget(_label(k.get("title") or "", "small", "muted", wrap=True))
                ev = (k.get("events") or [])[-1:] 
                if ev:
                    v.addWidget(_label(str(ev[0].get("text", ""))[:200], "caption", "faint", wrap=True))
                self.detail.addWidget(f)
        evs = [e for e in (t.get("events") or [])
               if e.get("kind") in ("progress", "tool", "note", "state", "finding",
                                    "delegation", "delegated")][-30:]
        if evs:
            self.detail.addSpacing(6)
            self.detail.addWidget(_label("ACTIVITY", "eyebrow", "eyebrow"))
            for e in evs:
                ts = e.get("t") or e.get("ts")
                when = ""
                try:
                    when = datetime.fromtimestamp(float(ts)).strftime("%H:%M:%S  ")
                except Exception:
                    pass
                self.detail.addWidget(_label(when + str(e.get("text", ""))[:300],
                                             "small", "muted", wrap=True))
        self.detail.addStretch(1)


def _vsep(P):
    f = QFrame()
    f.setFixedWidth(1)
    f.setStyleSheet(f"background:{P.hair};")
    return f


def _status_word(st: str) -> str:
    return {"running": "Running", "queued": "Queued", "scheduled": "Scheduled",
            "waiting_children": "Agents working", "waiting_dependency": "Waiting",
            "waiting_quota": "Waiting for quota", "done": "Done", "failed": "Failed",
            "cancelled": "Cancelled"}.get(st, st.capitalize() if st else "—")


def _status_col(st: str, P) -> str:
    if st in ACTIVE:
        return P.accent
    return {"done": P.ok, "failed": P.err}.get(st, P.text3)


# ── learning / memory ──────────────────────────────────────────────────────

class ListPage(QWidget):
    """Shared shape for Learning and Memory: title, search, cards, one
    action that opens the existing (full-featured) editor."""

    def __init__(self, ws, title, subtitle, action_text, action):
        super().__init__()
        self.ws = ws
        lay = QVBoxLayout(self)
        lay.setContentsMargins(40, 28, 40, 24)
        lay.setSpacing(10)
        head = QHBoxLayout()
        tc = QVBoxLayout()
        tc.setSpacing(2)
        tc.addWidget(_label(title, "display"))
        tc.addWidget(_label(subtitle, "small", "muted"))
        head.addLayout(tc, 1)
        head.addWidget(_button(action_text, "primary", action), 0, Qt.AlignmentFlag.AlignTop)
        lay.addLayout(head)
        self.search = QLineEdit()
        self.search.setObjectName("search")
        self.search.setPlaceholderText("Search")
        self.search.setMaximumWidth(360)
        self.search.textChanged.connect(lambda *_: self.refresh())
        lay.addWidget(self.search)
        sc = QScrollArea()
        sc.setWidgetResizable(True)
        inner = QWidget()
        inner.setMaximumWidth(860)
        self.rows = QVBoxLayout(inner)
        self.rows.setContentsMargins(0, 6, 0, 0)
        self.rows.setSpacing(8)
        sc.setWidget(inner)
        lay.addWidget(sc, 1)

    def card(self, title, body, badge="", badge_col=None):
        P = self.ws.P
        f = QFrame()
        f.setObjectName("card")
        v = QVBoxLayout(f)
        v.setContentsMargins(16, 12, 16, 12)
        v.setSpacing(4)
        h = QHBoxLayout()
        h.addWidget(_label(title, "body_m", wrap=True), 1)
        if badge:
            b = _label(badge, "caption")
            b.setStyleSheet(f"color:{badge_col or P.text2}; padding:2px 8px; border-radius:9px;"
                            f"background:{P.surface_hi};")
            h.addWidget(b, 0, Qt.AlignmentFlag.AlignTop)
        v.addLayout(h)
        if body:
            v.addWidget(_label(body, "small", "muted", wrap=True))
        return f


class LearningPage(ListPage):
    def __init__(self, ws):
        super().__init__(ws, "Learning", "Instructions, skills and workflows Thozha follows — "
                         "only approved ones are active.", "Open editor", ws.open_learning)

    def refresh(self):
        _clear(self.rows)
        P = self.ws.P
        q = self.search.text().strip().lower()
        try:
            from core.workflows import WorkflowStore
            from core.paths import memory_dir
            items = WorkflowStore(memory_dir() / "workflows.json").list()
        except Exception as exc:
            items = []
            self.rows.addWidget(_label(f"Couldn’t read the learning store: {exc}", "small", "muted"))
        shown = 0
        for w in items:
            text = f"{w.get('name', '')} {w.get('instructions', '')} {w.get('trigger', '')}"
            if q and q not in text.lower():
                continue
            st = w.get("state", "")
            badge, col = (("Approved", P.ok) if st == "reviewed" else
                          ("Needs review", P.accent) if st in ("draft", "pending") else
                          (st.capitalize(), P.text2))
            body = (w.get("instructions") or w.get("trigger") or "")[:260]
            runs = w.get("runs", 0)
            if runs:
                body += f"\nRun {runs}×"
            self.rows.addWidget(self.card(w.get("name") or w.get("id"), body, badge, col))
            shown += 1
        if not shown:
            self.rows.addWidget(_label("Nothing learned yet. Say “from now on…” or use Teach Mode "
                                       "in the editor.", "body", "faint", wrap=True))
        self.rows.addStretch(1)


class MemoryPage(ListPage):
    def __init__(self, ws):
        super().__init__(ws, "Memory", "What Thozha remembers about you. Editable and deletable.",
                         "Edit memory", ws.open_memory)

    def refresh(self):
        _clear(self.rows)
        q = self.search.text().strip().lower()
        try:
            from memory.memory_manager import load_memory
            mem = load_memory()
        except Exception:
            mem = {}
        shown = 0
        for cat, items in mem.items():
            if not isinstance(items, dict):
                continue
            for key, entry in items.items():
                if not isinstance(entry, dict) or "value" not in entry:
                    continue
                k = key.replace("_", " ").capitalize()
                v = str(entry.get("value"))[:300]
                if q and q not in f"{cat} {k} {v}".lower():
                    continue
                self.rows.addWidget(self.card(k, v, cat.replace("_", " ")))
                shown += 1
        if not shown:
            self.rows.addWidget(_label("No memories match." if q else
                                       "Nothing remembered yet.", "body", "faint"))
        self.rows.addStretch(1)


# ── home ───────────────────────────────────────────────────────────────────

class HomePage(QWidget):
    def __init__(self, ws):
        super().__init__()
        self.ws = ws
        lay = QVBoxLayout(self)
        lay.setContentsMargins(48, 40, 48, 32)
        lay.setSpacing(6)
        self.greet = _label("", "display")
        lay.addWidget(self.greet)
        self.sub = _label("", "body", "muted")
        lay.addWidget(self.sub)
        lay.addSpacing(18)
        grid = QHBoxLayout()
        grid.setSpacing(16)
        self.col_tasks = self._section("Running now")
        self.col_conv = self._section("Recent conversation")
        grid.addWidget(self.col_tasks[0], 1)
        grid.addWidget(self.col_conv[0], 1)
        lay.addLayout(grid, 1)

    def _section(self, title):
        f = QFrame()
        f.setObjectName("card")
        v = QVBoxLayout(f)
        v.setContentsMargins(18, 16, 18, 16)
        v.setSpacing(8)
        v.addWidget(_label(title.upper(), "eyebrow", "eyebrow"))
        body = QVBoxLayout()
        body.setSpacing(8)
        v.addLayout(body)
        v.addStretch(1)
        return f, body

    def refresh(self):
        h = datetime.now().hour
        part = "morning" if h < 12 else "afternoon" if h < 18 else "evening"
        self.greet.setText(f"Good {part}.")
        self.sub.setText(self.ws.status_sentence())
        body = self.col_tasks[1]
        _clear(body)
        try:
            from core.tasks import desktop
            eng = desktop.engine()
            tasks = [t for t in (eng.list(30) if eng else [])
                     if t.get("status") in ACTIVE and not t.get("parent_task_id")]
        except Exception:
            tasks = []
        for t in tasks[:5]:
            row = _label(f"{t.get('title')}  ·  {_status_word(t.get('status', ''))}",
                         "body", wrap=True)
            body.addWidget(row)
        if not tasks:
            body.addWidget(_label("Nothing in the background.", "body", "faint"))
        body.addWidget(_button("Open tasks", "ghost", lambda: self.ws.go("tasks")),
                       0, Qt.AlignmentFlag.AlignLeft)
        body = self.col_conv[1]
        _clear(body)
        try:
            from memory.conversation_history import list_turns
            turns = list_turns(limit=6)
        except Exception:
            turns = []
        for t in turns[-4:]:
            who = "You" if t.get("role") == "user" else _assistant_display_name()
            txt = t.get("text", "")
            body.addWidget(_label(f"{who}: {txt[:140]}{'…' if len(txt) > 140 else ''}",
                                  "small", "muted" if who == "You" else None, wrap=True))
        if not turns:
            body.addWidget(_label("No conversations yet.", "body", "faint"))
        body.addWidget(_button("Continue conversation", "ghost", lambda: self.ws.go("chat")),
                       0, Qt.AlignmentFlag.AlignLeft)


# ── settings ───────────────────────────────────────────────────────────────

class SettingsPage(QWidget):
    def __init__(self, ws):
        super().__init__()
        self.ws = ws
        win = ws.win
        sc = QScrollArea()
        sc.setWidgetResizable(True)
        outer = QVBoxLayout(self)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.addWidget(sc)
        inner = QWidget()
        inner.setMaximumWidth(820)
        lay = QVBoxLayout(inner)
        lay.setContentsMargins(48, 32, 48, 32)
        lay.setSpacing(6)
        sc.setWidget(inner)
        lay.addWidget(_label("Settings", "display"))
        lay.addSpacing(10)

        def section(title, rows):
            lay.addSpacing(12)
            lay.addWidget(_label(title.upper(), "eyebrow", "eyebrow"))
            f = QFrame()
            f.setObjectName("card")
            v = QVBoxLayout(f)
            v.setContentsMargins(16, 6, 16, 6)
            v.setSpacing(0)
            for i, (name, desc, btn_text, slot) in enumerate(rows):
                if i:
                    v.addWidget(_sep())
                r = QHBoxLayout()
                r.setContentsMargins(0, 10, 0, 10)
                c = QVBoxLayout()
                c.setSpacing(2)
                c.addWidget(_label(name, "body_m"))
                if desc:
                    c.addWidget(_label(desc, "small", "muted", wrap=True))
                r.addLayout(c, 1)
                if btn_text:
                    r.addWidget(_button(btn_text, "btn", slot), 0, Qt.AlignmentFlag.AlignVCenter)
                v.addLayout(r)
            lay.addWidget(f)

        g = lambda name: getattr(win, name, None) or (lambda: None)
        section("Appearance", [
            ("Theme", "Follow macOS, or force light or dark.", "System · Light · Dark", ws.cycle_theme),
            ("Name and voice", "What the assistant is called and how it sounds.", "Customize…",
             g("_open_customize")),
        ])
        lay.addSpacing(12)
        lay.addWidget(_label("NOTCH GLOW", "eyebrow", "eyebrow"))
        lay.addWidget(GlowSettings(ws))
        lay.addSpacing(12)
        lay.addWidget(_label("VOICE STUDIO", "eyebrow", "eyebrow"))
        lay.addWidget(VoiceStudio(ws))
        lay.addSpacing(12)
        lay.addWidget(_label("MICROPHONE", "eyebrow", "eyebrow"))
        lay.addWidget(MicSettings(ws))
        section("Voice", [
            ("Audio devices", "Microphone and speaker Thozha uses.", "Choose…", g("_open_audio_devices")),
            ("Wake word", "Local, opt-in. Thozha only listens for the phrase.", "Toggle", g("_toggle_wake_word")),
            ("Push to talk", "Hold a key to speak.", "Toggle", g("_toggle_ptt")),
        ])
        section("Intelligence providers", [
            ("Providers", "Gemini Live for conversation, GPT via Codex for complex work.", "Manage…",
             g("_open_providers")),
        ])
        section("Desktop interaction & Thozha Pointer", [
            ("Permissions", "What Thozha may do without asking.", "Open…", g("_open_permissions")),
            ("Screenshot pointer fallback", "Allow physical pointer clicks when Accessibility can’t "
             "reach a control.", "Toggle", g("_toggle_screen_pointer_fallback")),
            ("Ghost cursor", "Size, speed and demo mode live in config/ghost_cursor.json.", "", None),
        ])
        section("Learning & memory", [
            ("Learning Center", "Teach Mode, instructions, skills, versions.", "Open…", ws.open_learning),
            ("Memory", "Everything Thozha remembers.", "Open…", ws.open_memory),
            ("Conversation history", "Search and delete past conversations.", "Open…", g("_open_history")),
        ])
        section("Companion & plugins", [
            ("Android companion", "Pair your phone.", "Open…", g("_open_companion")),
            ("Plugins", "Installed extensions.", "Manage…", g("_open_plugin_manager")),
        ])
        section("Diagnostics", [
            ("Execution traces", "Redacted, correlated traces of tasks and desktop actions "
             "(~/Library/Logs/Thozha/trace.jsonl, rotated at 2 MB).", "Export report…",
             lambda: _export_diag(ws)),
            ("Classic dashboard", "The original Mark interface, kept as a recovery view.",
             "Switch", ws.show_legacy),
        ])
        lay.addStretch(1)


def _export_diag(ws):
    try:
        from core import diagnostics
        path = diagnostics.export_report()
        ws.win._log_sig.emit(f"SYS: Redacted diagnostic report saved to {path}")
        import subprocess
        subprocess.Popen(["open", "-R", str(path)])
    except Exception as exc:
        ws.win._log_sig.emit(f"ERR: Diagnostic export failed ({type(exc).__name__}).")


class MicSettings(QFrame):
    """Speech gate controls + a live, content-free meter of the REAL gate.
    Sensitivity changes apply immediately to the running microphone path."""

    def __init__(self, ws):
        super().__init__()
        self.setObjectName("card")
        from PyQt6.QtWidgets import QSlider
        from memory.config_manager import load_api_keys
        g = dict((load_api_keys() or {}).get("speech_gate") or {})
        v = QVBoxLayout(self)
        v.setContentsMargins(16, 12, 16, 12)
        v.setSpacing(8)
        v.addWidget(_label("Noise filter sends only speech above the room's background to "
                           "Gemini. Lower sensitivity passes quieter speech (and more noise).",
                           "small", "muted", wrap=True))
        row = QHBoxLayout()
        row.addWidget(_label("Noise filter", "body_m"))
        self.toggle = _button("", "btn", self._toggle)
        self.toggle.setCheckable(True)
        self.enabled = bool(g.get("enabled", True))
        row.addStretch(1)
        row.addWidget(self.toggle)
        v.addLayout(row)
        row = QHBoxLayout()
        row.addWidget(_label("Sensitivity", "body_m"))
        self.slider = QSlider(Qt.Orientation.Horizontal)
        self.slider.setRange(13, 60)          # ratio ×10: 1.3 … 6.0
        self.slider.setValue(int(round(float(g.get("ratio", 2.0)) * 10)))
        self.slider.setInvertedAppearance(True)   # right = more sensitive
        self.val = _label("", "body")
        self.slider.valueChanged.connect(lambda x: self.val.setText(f"×{x / 10:.1f}"))
        self.slider.sliderReleased.connect(self._save)
        self.val.setText(f"×{self.slider.value() / 10:.1f}")
        row.addWidget(self.slider, 1)
        row.addWidget(self.val)
        v.addLayout(row)
        self.meter = _label("Meter: microphone not running", "small", "muted", wrap=True)
        v.addWidget(self.meter)
        self._sync()
        self._timer = QTimer(self)
        self._timer.timeout.connect(self._tick)
        self._timer.start(400)

    def _sync(self):
        self.toggle.setChecked(self.enabled)
        self.toggle.setText("On" if self.enabled else "Off")

    def _toggle(self):
        from core.speech_gate import apply_settings
        self.enabled = not self.enabled
        apply_settings(enabled=self.enabled)
        self._sync()

    def _save(self):
        from core.speech_gate import apply_settings
        apply_settings(ratio=self.slider.value() / 10)

    def _tick(self):
        if not self.isVisible():
            return
        try:
            from core.speech_gate import meter
            m = meter()
        except Exception:
            return
        if not m.get("available"):
            self.meter.setText("Meter: microphone not running")
            return
        state = "SPEECH" if m["open"] else "filtered"
        passed = m["passed"] / max(1, m["blocks"]) * 100
        self.meter.setText(
            f"Level {m['last_dbfs']:.0f} dBFS · background {m['noise_floor_dbfs']:.0f} · "
            f"threshold {m['threshold_dbfs']:.0f} · {state} · {passed:.0f}% sent · "
            f"{m['onsets']} utterances · {m['clipped_blocks']} clipped")


class GlowSettings(QFrame):
    """Notch glow: style, colour, intensity. Each change is saved and the live
    island pulses once so you can see it immediately."""

    STYLES = (("rim", "Rim"), ("hairline", "Hairline"), ("lip", "Lip"))
    COLOURS = (("pearl", "Pearl"), ("champagne", "Champagne"), ("white", "White"), ("off", "Off"))

    def __init__(self, ws):
        super().__init__()
        self.ws = ws
        self.setObjectName("card")
        from memory.config_manager import load_api_keys
        c = load_api_keys() or {}
        self.style = str(c.get("island_glow_style", "rim"))
        self.colour = str(c.get("island_glow", "pearl"))
        v = QVBoxLayout(self)
        v.setContentsMargins(16, 12, 16, 12)
        v.setSpacing(10)
        self.btns = {}
        for key, opts in (("style", self.STYLES), ("colour", self.COLOURS)):
            row = QHBoxLayout()
            row.setSpacing(6)
            row.addWidget(_label("Style" if key == "style" else "Colour", "body_m"))
            row.addSpacing(8)
            for val, text in opts:
                b = _button(text, "btn", lambda _=False, k=key, x=val: self._pick(k, x))
                b.setCheckable(True)
                self.btns[(key, val)] = b
                row.addWidget(b)
            row.addStretch(1)
            v.addLayout(row)
        from PyQt6.QtWidgets import QSlider
        self.sliders = {}
        self.vals = {}
        specs = (
            ("intensity", "Intensity", 20, 200, 70,
             lambda: float(c.get("island_glow_intensity", 0.7)) * 100, 100, "{:.2f}"),
            ("spread", "Spread", 4, 24, 12,
             lambda: float(c.get("island_glow_spread", 12.0)), 1, "{:.0f} pt"),
            ("softness", "Softness", 0, 100, 60,
             lambda: float(c.get("island_glow_softness", 0.6)) * 100, 100, "{:.2f}"),
        )
        for key, label, lo, hi, dflt, read, div, fmt in specs:
            row = QHBoxLayout()
            row.addWidget(_label(label, "body_m"))
            sl = QSlider(Qt.Orientation.Horizontal)
            sl.setRange(lo, hi)
            try:
                sl.setValue(int(round(read())))
            except Exception:
                sl.setValue(dflt)
            val = _label("", "body")
            sl.valueChanged.connect(
                lambda x, k=key, d=div, f=fmt: self._show(k, x, d, f))
            sl.sliderReleased.connect(self._save)
            self.sliders[key], self.vals[key] = sl, (val, div, fmt)
            self._show(key, sl.value(), div, fmt)
            row.addWidget(sl, 1)
            row.addWidget(val)
            v.addLayout(row)
        self._sync()

    def _show(self, key, x, div, fmt):
        val, _d, _f = self.vals[key]
        val.setText(fmt.format(x / div))

    def _sync(self):
        for (k, x), b in self.btns.items():
            b.setChecked((self.style if k == "style" else self.colour) == x)

    def _pick(self, key, val):
        if key == "style":
            self.style = val
        else:
            self.colour = val
        self._sync()
        self._save()

    def _save(self):
        from memory.config_manager import save_island_glow
        save_island_glow(self.colour, self.sliders["intensity"].value() / 100, self.style,
                         spread=float(self.sliders["spread"].value()),
                         softness=self.sliders["softness"].value() / 100)
        isl = getattr(self.ws.win, "_island", None)
        if isl is not None:
            isl.reload_glow(preview=True)


class VoiceStudio(QFrame):
    """Real Gemini prebuilt voices (verified against the live model). Selecting
    one saves it and rebuilds the voice session at the next turn boundary,
    carrying recent conversation over. Preview = a short line spoken by a
    one-off Live session with that voice (needs network)."""

    def __init__(self, ws):
        super().__init__()
        self.ws = ws
        self.setObjectName("card")
        from core import voice_catalog as vc
        from memory.config_manager import get_voice
        self.vc = vc
        v = QVBoxLayout(self)
        v.setContentsMargins(16, 12, 16, 12)
        v.setSpacing(10)
        self.current = _label("", "body_m")
        v.addWidget(self.current)
        row = QHBoxLayout()
        row.setSpacing(8)
        self.reg = "feminine" if vc.VOICES.get(get_voice(), ("masculine",))[0] == "feminine" else "masculine"
        self.btn_f = _button("Feminine", "btn", lambda: self._set_reg("feminine"))
        self.btn_m = _button("Masculine", "btn", lambda: self._set_reg("masculine"))
        row.addWidget(self.btn_f)
        row.addWidget(self.btn_m)
        row.addStretch(1)
        self.btn_prev = _button("Preview", "btn", self._preview)
        self.btn_reset = _button("Restore default", "btn", lambda: self._choose(vc.DEFAULT_VOICE))
        row.addWidget(self.btn_prev)
        row.addWidget(self.btn_reset)
        v.addLayout(row)
        self.grid = QGridLayout()
        self.grid.setHorizontalSpacing(8)
        self.grid.setVerticalSpacing(8)
        v.addLayout(self.grid)
        v.addWidget(_label("Gemini Live prebuilt voices. Changing voice reconnects the voice "
                           "session after the current reply; background tasks keep running and "
                           "recent conversation is carried over. No pitch effects are used.",
                           "small", "muted", wrap=True))
        self._sel = get_voice()
        self._render()

    def _set_reg(self, reg):
        self.reg = reg
        self._render()

    def _render(self):
        while self.grid.count():
            w = self.grid.takeAt(0).widget()
            if w:
                w.deleteLater()
        from memory.config_manager import get_voice
        cur = get_voice()
        self.current.setText(f"Current voice · {self.vc.describe(cur)}")
        for i, name in enumerate(self.vc.by_register(self.reg)):
            style = self.vc.VOICES[name][1]
            b = _button(f"{name}  ·  {style}" + ("  ✓" if name == cur else ""),
                        "primary" if name == cur else "btn",
                        lambda _=False, n=name: self._choose(n))
            self.grid.addWidget(b, i // 3, i % 3)
        self.btn_f.setObjectName("primary" if self.reg == "feminine" else "btn")
        self.btn_m.setObjectName("primary" if self.reg == "masculine" else "btn")
        for b in (self.btn_f, self.btn_m):
            b.style().unpolish(b); b.style().polish(b)

    def _choose(self, name):
        from memory.config_manager import save_voice, get_voice
        if name == get_voice():
            return
        save_voice(name)
        cb = getattr(self.ws.win, "on_voice_change", None)
        if callable(cb):
            cb()
        self.ws.win._log_sig.emit(f"SYS: Voice set to {self.vc.describe(name)}.")
        self._render()

    def _preview(self):
        from memory.config_manager import get_voice
        name = get_voice()
        self.btn_prev.setEnabled(False)
        self.btn_prev.setText("Playing…")
        import threading

        def run():
            ok = _preview_voice(name)
            QTimer.singleShot(0, lambda: (self.btn_prev.setEnabled(True),
                                          self.btn_prev.setText("Preview" if ok else "Preview failed")))
        threading.Thread(target=run, daemon=True).start()


def _preview_voice(name: str) -> bool:
    """One short, separate Live call that only speaks a sample sentence."""
    try:
        import asyncio
        import numpy as np
        import sounddevice as sd
        from google import genai
        from google.genai import types
        from memory.config_manager import get_gemini_key

        async def go():
            c = genai.Client(api_key=get_gemini_key(), http_options={"api_version": "v1beta"})
            cfg = types.LiveConnectConfig(
                response_modalities=["AUDIO"],
                speech_config=types.SpeechConfig(voice_config=types.VoiceConfig(
                    prebuilt_voice_config=types.PrebuiltVoiceConfig(voice_name=name))))
            buf = bytearray()
            async with c.aio.live.connect(model="models/gemini-3.1-flash-live-preview", config=cfg) as s:
                await s.send_client_content(turns={"role": "user", "parts": [{"text":
                    "In one short friendly sentence, introduce yourself as Thozha's new voice."}]},
                    turn_complete=True)
                async for r in s.receive():
                    if r.data:
                        buf.extend(r.data)
                    if r.server_content and r.server_content.turn_complete:
                        break
            return bytes(buf)
        pcm = asyncio.run(asyncio.wait_for(go(), 25))
        if not pcm:
            return False
        sd.play(np.frombuffer(pcm, dtype=np.int16), 24000, blocking=True)
        return True
    except Exception:
        return False


# ── shell ──────────────────────────────────────────────────────────────────

class Workspace(QWidget):
    def apply_identity(self, name: str) -> None:
        """Assistant renamed: update the wordmark; new bubbles read the name live."""
        wm = getattr(self, "_wordmark", None)
        if wm is not None and name:
            wm.setText(name)

    NAV = (("home", "Home"), ("chat", "Conversation"), ("tasks", "Tasks"),
           ("learning", "Learning"), ("memory", "Memory"), ("settings", "Settings"))

    def __init__(self, win, parent=None):
        super().__init__(parent)
        self.win = win
        self.setObjectName("ws")
        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        from gui.theme import _read_full_config
        self._theme = str(_read_full_config().get("ui_appearance", "system"))
        self.P = D.palette(self._theme)
        self.setStyleSheet(_css(self.P))
        self._state = "idle"
        self._name = "you"
        self._running = 0

        root = QHBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)
        side = QWidget()
        side.setObjectName("sidebar")
        side.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        side.setFixedWidth(212)
        sl = QVBoxLayout(side)
        sl.setContentsMargins(12, 40, 12, 16)
        sl.setSpacing(2)
        brand = QHBoxLayout()
        brand.setContentsMargins(8, 0, 0, 18)
        brand.setSpacing(10)
        self.seed = Seed(26)
        brand.addWidget(self.seed)
        wm = _label(_assistant_display_name(), "title")
        self._wordmark = wm
        wm.setFont(D.font("title"))
        brand.addWidget(wm)
        brand.addStretch(1)
        sl.addLayout(brand)
        self._nav: dict[str, QPushButton] = {}
        for key, text in self.NAV:
            b = _button(text, "nav", lambda _=False, k=key: self.go(k))
            b.setCheckable(True)
            sl.addWidget(b)
            self._nav[key] = b
        sl.addStretch(1)
        self.status = _label("", "caption", "muted", wrap=True)
        self.status.setContentsMargins(8, 0, 8, 0)
        sl.addWidget(self.status)
        root.addWidget(side)

        self.stack = QStackedWidget()
        self.home = HomePage(self)
        self.chat = ConversationPage(self)
        self.tasks = TasksPage(self)
        self.learning = LearningPage(self)
        self.memory = MemoryPage(self)
        self.settings = SettingsPage(self)
        self._pages = {"home": self.home, "chat": self.chat, "tasks": self.tasks,
                       "learning": self.learning, "memory": self.memory,
                       "settings": self.settings}
        for w in self._pages.values():
            self.stack.addWidget(w)
        root.addWidget(self.stack, 1)

        c = self.chat.composer
        c.submitted.connect(self._submit)
        c.file_dropped.connect(lambda p: getattr(win, "_on_file_selected", lambda _p: None)(p))
        c.mic.clicked.connect(lambda: getattr(win, "_toggle_mute")())
        c.stop.clicked.connect(lambda: getattr(win, "_do_interrupt")())

        self._poll = QTimer(self)
        self._poll.setInterval(1500)
        self._poll.timeout.connect(self._refresh_current)
        self._poll.start()
        self._load_active_conversation()
        self.go("chat")
        self._update_status()

    # navigation
    def go(self, key: str):
        for k, b in self._nav.items():
            b.setChecked(k == key)
        page = self._pages[key]
        self.stack.setCurrentWidget(page)
        if hasattr(page, "refresh"):
            page.refresh()
        if key == "chat":
            QTimer.singleShot(0, lambda: self.chat.composer.edit.setFocus())

    def _refresh_current(self):
        if not self.isVisible():
            return
        w = self.stack.currentWidget()
        if w in (self.tasks, self.home) and hasattr(w, "refresh"):
            w.refresh()

    # conversations (5.1) — the store is the single authority
    def _load_active_conversation(self):
        try:
            from memory.conversations import store
            st = store()
            self.chat.reset()
            self.chat.load_history(st.turns(st.active(), limit=40))
        except Exception:
            pass
        self.chat.rail.refresh()

    def new_conversation(self):
        from memory.conversations import store
        store().create()          # store listeners rebuild the voice session
        self.after_conversation_change()

    def switch_conversation(self, cid: str):
        from memory.conversations import store
        store().switch(cid)
        self.after_conversation_change()

    def after_conversation_change(self):
        self._load_active_conversation()
        f = getattr(self.win, "_refresh_island_conversations", None)
        if f:
            f()

    # actions into the existing window
    def _submit(self, text: str):
        f = getattr(self.win, "_island_submit", None)
        if f:
            f(text)

    def open_learning(self):
        self.win._open_learning_center()

    def open_memory(self):
        self.win._open_memory_panel()

    def show_legacy(self):
        self.hide()

    def cycle_theme(self):
        order = ["system", "light", "dark"]
        self._theme = order[(order.index(self._theme) + 1) % 3] if self._theme in order else "light"
        try:
            from memory.config_manager import update_config
            update_config(ui_appearance=self._theme)
        except Exception:
            pass
        self.P = D.palette(self._theme)
        self.setStyleSheet(_css(self.P))
        self.win._log_sig.emit(f"SYS: Appearance: {self._theme}")

    # runtime feeds (Qt thread, via MainWindow signals)
    def on_log(self, text: str):
        head, sep, rest = (text or "").partition(":")
        h = head.strip().lower()
        rest = rest.strip()
        if sep and h == "you":
            self.chat.message("you", rest)
        elif sep and h in ("thozha", "jarvis", (self.win._assistant_name or "").lower()):
            self.chat.message("thozha", rest)
        elif text.strip():
            line = rest if (sep and h in ("sys", "err", "file", "share")) else text.strip()
            self.chat.activity(line)

    def live_transcript(self, who: str, text: str):
        if text:
            self.chat.message("you" if who == "you" else "thozha", text, final=False)

    def set_state(self, state: str):
        s = (state or "").upper()
        self._state = {"THINKING": "thinking", "SPEAKING": "speaking", "LISTENING": "listening",
                       "MUTED": "muted", "OFFLINE": "offline", "CONNECTING": "offline",
                       "RECONNECTING": "offline"}.get(s, "idle")
        self.seed.set_state("working" if (self._state == "idle" and self._running) else self._state)
        self._update_status()

    def set_level(self, lv: float):
        self.seed.set_level(lv)

    def on_task(self, tid, status, title, stage):
        try:
            from core.tasks import desktop
            eng = desktop.engine()
            self._running = sum(1 for t in (eng.list(30) if eng else [])
                                if t.get("status") in ACTIVE and not t.get("parent_task_id"))
        except Exception:
            pass
        self.set_state(self._state.upper())
        if status in ("done", "failed", "cancelled"):
            self.chat.activity(f"Task {_status_word(status).lower()}: {title}")

    def status_sentence(self) -> str:
        base = {"thinking": "Thinking…", "speaking": "Speaking.", "listening": "Listening.",
                "muted": "Microphone is muted.", "offline": "Reconnecting to Gemini…"}.get(
            self._state, "Ready when you are.")
        if self._running:
            base += f"  {self._running} task{'s' if self._running > 1 else ''} running in the background."
        return base

    def _update_status(self):
        self.status.setText(self.status_sentence())
