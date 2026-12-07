"""Explicit, single-display region selection. Qt thread only; no input injection."""
from __future__ import annotations

from PyQt6.QtCore import QPoint, QRect, Qt, QTimer, pyqtSignal
from PyQt6.QtGui import QColor, QPainter, QPen
from PyQt6.QtWidgets import QDialog, QLabel, QScrollArea, QVBoxLayout

from gui.style import hud_font
from gui.theme import C


def selected_region(start, end, display):
    """Normalize a drag into half-open global point bounds, clamped to one display."""
    left, top, width, height = display
    x1, x2 = sorted((start[0], end[0]))
    y1, y2 = sorted((start[1], end[1]))
    x1, x2 = max(0, x1), min(width, x2)
    y1, y2 = max(0, y1), min(height, y2)
    if x2 - x1 < 4 or y2 - y1 < 4:
        return None
    return left + x1, top + y1, x2 - x1, y2 - y1


class RegionPicker(QDialog):
    """A temporary human-operated overlay, separate from the passive cursor."""

    selected = pyqtSignal(object, object)  # (display points, region points)

    def __init__(self, parent, screen):
        super().__init__(parent, Qt.WindowType.FramelessWindowHint | Qt.WindowType.WindowStaysOnTopHint)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground)
        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
        self.setWindowModality(Qt.WindowModality.ApplicationModal)
        self.setCursor(Qt.CursorShape.CrossCursor)
        self._start = self._end = None
        self._screen = screen
        geometry = screen.geometry()
        self._display = geometry.getRect()
        self.winId()
        self.windowHandle().setScreen(screen)
        self.setGeometry(geometry)
        screen.geometryChanged.connect(self.reject)
        screen.destroyed.connect(self.reject)
        self._expiry = QTimer(self)
        self._expiry.setSingleShot(True)
        self._expiry.timeout.connect(self.reject)
        self._expiry.start(20_000)

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton:
            self._start = self._end = event.position().toPoint()
            self.update()

    def mouseMoveEvent(self, event):
        if self._start is not None:
            self._end = event.position().toPoint()
            self.update()

    def _region(self):
        if self._start is None:
            return None
        return selected_region((self._start.x(), self._start.y()), (self._end.x(), self._end.y()), self._display)

    def mouseReleaseEvent(self, event):
        if event.button() != Qt.MouseButton.LeftButton or self._start is None:
            return
        self._end = event.position().toPoint()
        region = self._region()
        if region is None:
            self._start = self._end = None
            self.update()
            return
        if self.geometry().getRect() != self._display or self.windowHandle().screen() is not self._screen:
            self.reject()
            return
        self.hide()
        self.selected.emit(self._display, region)
        self.accept()

    def paintEvent(self, _event):
        painter = QPainter(self)
        painter.fillRect(self.rect(), QColor(0, 0, 0, 108))
        region = self._region()
        if region is not None:
            x, y, w, h = region
            frame = QRect(x - self._display[0], y - self._display[1], w, h)
            painter.setCompositionMode(QPainter.CompositionMode.CompositionMode_Clear)
            painter.fillRect(frame, Qt.GlobalColor.transparent)
            painter.setCompositionMode(QPainter.CompositionMode.CompositionMode_SourceOver)
            painter.setPen(QPen(QColor(C.PRI), 2))
            painter.drawRect(frame.adjusted(0, 0, -1, -1))
        painter.setFont(hud_font(14))
        painter.setPen(Qt.GlobalColor.white)
        painter.drawText(QPoint(20, 32), "Drag to select a region for local capture • Esc to cancel")


def show_local_preview(parent, pixmap, description):
    """Display only in memory; the preview is never persisted or uploaded."""
    dialog = QDialog(parent)
    dialog.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
    dialog.setWindowTitle("Selected Screen Region · Local Preview")
    layout = QVBoxLayout(dialog)
    layout.addWidget(QLabel(description))
    image = QLabel()
    image.setPixmap(pixmap)
    scroll = QScrollArea(dialog)
    scroll.setWidget(image)
    layout.addWidget(scroll)
    dialog.resize(min(840, pixmap.width() + 48), min(620, pixmap.height() + 80))
    dialog.show()
