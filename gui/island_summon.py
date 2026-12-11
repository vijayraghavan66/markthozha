"""Ways to summon the island besides hovering: a global shortcut (default
⌃⌥Space, configurable via ``island_shortcut``) and a menu bar item.

The shortcut is observed with an NSEvent *monitor* — it only watches for the
one chord and never consumes, records or forwards other keystrokes.
"""
from __future__ import annotations

from PyQt6.QtCore import QObject, pyqtSignal, QTimer

_MODS = {"ctrl": 1 << 18, "control": 1 << 18, "alt": 1 << 19, "option": 1 << 19,
         "opt": 1 << 19, "shift": 1 << 17, "cmd": 1 << 20, "command": 1 << 20}
_KEYS = {"space": 49, "return": 36, "j": 38, "t": 17, "k": 40, "period": 47}
_MASK = (1 << 17) | (1 << 18) | (1 << 19) | (1 << 20)


def parse_chord(text: str):
    parts = [p.strip().lower() for p in (text or "ctrl+alt+space").split("+") if p.strip()]
    mods = 0
    key = None
    for p in parts:
        if p in _MODS:
            mods |= _MODS[p]
        elif p in _KEYS:
            key = _KEYS[p]
    if key is None or not mods:
        return _MODS["ctrl"] | _MODS["alt"], _KEYS["space"]
    return mods, key


class Summoner(QObject):
    summoned = pyqtSignal()

    def __init__(self, chord: str = "ctrl+alt+space", parent=None):
        super().__init__(parent)
        self._mods, self._key = parse_chord(chord)
        self._monitors = []
        self._tray = None

    def matches(self, mods: int, keycode: int) -> bool:
        return keycode == self._key and (mods & _MASK) == self._mods

    def start(self, with_menu_bar: bool = True) -> str:
        scope = "off"
        try:
            from AppKit import NSEvent
            mask = 1 << 10   # NSEventMaskKeyDown

            def glob(ev):
                if self.matches(int(ev.modifierFlags()), int(ev.keyCode())):
                    QTimer.singleShot(0, self.summoned.emit)

            def local(ev):
                if self.matches(int(ev.modifierFlags()), int(ev.keyCode())):
                    QTimer.singleShot(0, self.summoned.emit)
                    return None
                return ev

            g = NSEvent.addGlobalMonitorForEventsMatchingMask_handler_(mask, glob)
            l = NSEvent.addLocalMonitorForEventsMatchingMask_handler_(mask, local)
            self._monitors = [m for m in (g, l) if m is not None]
            scope = "global" if g is not None else "app"
        except Exception as exc:
            print(f"[Island] shortcut unavailable ({type(exc).__name__})")
        if with_menu_bar:
            self._make_tray()
        return scope

    def _make_tray(self):
        try:
            from PyQt6.QtWidgets import QSystemTrayIcon, QMenu
            from PyQt6.QtGui import QIcon, QPixmap, QPainter, QColor
            from PyQt6.QtCore import Qt, QPointF
            pm = QPixmap(36, 36)
            pm.fill(Qt.GlobalColor.transparent)
            p = QPainter(pm)
            p.setRenderHint(QPainter.RenderHint.Antialiasing)
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(QColor(0, 0, 0))
            p.drawRoundedRect(4, 11, 28, 14, 7, 7)      # island glyph
            p.setBrush(QColor(0, 0, 0, 0))
            p.setCompositionMode(QPainter.CompositionMode.CompositionMode_Clear)
            p.drawEllipse(QPointF(11, 18), 2.6, 2.6)
            p.end()
            icon = QIcon(pm)
            icon.setIsMask(True)                          # adapts to light/dark menu bar
            tray = QSystemTrayIcon(icon, self)
            tray.setToolTip("Thozha")
            menu = QMenu()
            menu.addAction("Ask Thozha…").triggered.connect(self.summoned.emit)
            self._menu = menu
            tray.setContextMenu(menu)
            tray.activated.connect(lambda *_: None)
            tray.show()
            self._tray = tray
        except Exception as exc:
            print(f"[Island] menu bar item unavailable ({type(exc).__name__})")

    def add_menu_action(self, title: str, fn):
        if self._tray is not None:
            self._menu.addAction(title).triggered.connect(fn)

    def stop(self):
        try:
            from AppKit import NSEvent
            for m in self._monitors:
                NSEvent.removeMonitor_(m)
        except Exception:
            pass
        self._monitors = []
