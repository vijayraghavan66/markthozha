"""Native application shell for Thozha.app.

* Single instance: a per-user local socket. A second launch asks the running
  instance to show its workspace, then exits.
* Dock click / reopen: brings the workspace forward.
* Closing the workspace hides it; the island keeps running. Cmd-Q quits.
* App icon, About Thozha, and a launch-at-login LaunchAgent.
"""
from __future__ import annotations

import os
import plistlib
import subprocess
import sys
from pathlib import Path

from PyQt6.QtCore import QObject, Qt, pyqtSignal
from PyQt6.QtGui import QIcon
from PyQt6.QtNetwork import QLocalServer, QLocalSocket

# THOZHA_INSTANCE_SOCKET lets tests and side-by-side diagnostics run an
# isolated instance without contacting (or being redirected to) the real app.
SOCKET_NAME = os.environ.get("THOZHA_INSTANCE_SOCKET") or (
    f"com.vijay.thozha3.{os.getuid() if hasattr(os, 'getuid') else 'user'}")
PROJECT = Path(__file__).resolve().parent.parent
ICON_PATH = PROJECT / "macos" / "Thozha.icns"
LAUNCH_AGENT = Path.home() / "Library/LaunchAgents/com.vijay.thozha3.login.plist"
INSTALLED_APP = Path.home() / "Applications/Thozha.app"


def another_instance_running() -> bool:
    """True (and the other instance is asked to show itself) if Thozha already runs."""
    sock = QLocalSocket()
    sock.connectToServer(SOCKET_NAME)
    if sock.waitForConnected(300):
        sock.write(b"show\n")
        sock.waitForBytesWritten(300)
        sock.disconnectFromServer()
        return True
    return False


class AppShell(QObject):
    show_requested = pyqtSignal()

    def __init__(self, app, parent=None):
        super().__init__(parent)
        self._app = app
        self._server = QLocalServer(self)
        QLocalServer.removeServer(SOCKET_NAME)       # stale socket from a crash
        if self._server.listen(SOCKET_NAME):
            self._server.newConnection.connect(self._on_conn)
        if ICON_PATH.exists():
            app.setWindowIcon(QIcon(str(ICON_PATH)))
        app.setApplicationName("Thozha")
        app.setApplicationDisplayName("Thozha")
        app.setQuitOnLastWindowClosed(False)
        app.applicationStateChanged.connect(self._on_state)
        self._was_active = False

    def _on_conn(self):
        c = self._server.nextPendingConnection()
        if c is None:
            return
        c.readyRead.connect(lambda: (c.readAll(), self.show_requested.emit()))
        c.disconnected.connect(c.deleteLater)

    def _on_state(self, state):
        # Dock click on an already-running app with no visible window → reopen.
        active = state == Qt.ApplicationState.ApplicationActive
        if active and not self._was_active:
            from PyQt6.QtWidgets import QApplication
            visible = [w for w in QApplication.topLevelWidgets()
                       if w.isVisible() and w.isWindow()
                       and not (w.windowFlags() & Qt.WindowType.Tool)
                       and w.objectName() != "ThozhaIsland"]
            if not visible:
                self.show_requested.emit()
        self._was_active = active


def show_about(parent=None):
    from PyQt6.QtWidgets import QMessageBox
    try:
        ver = subprocess.run(["git", "-C", str(PROJECT), "describe", "--tags", "--always"],
                             capture_output=True, text=True, timeout=2).stdout.strip()
    except Exception:
        ver = "dev"
    box = QMessageBox(parent)
    box.setWindowTitle("About Thozha")
    if ICON_PATH.exists():
        box.setIconPixmap(QIcon(str(ICON_PATH)).pixmap(96, 96))
    box.setText("<b style='font-size:18px'>Thozha</b><br>Version 5.0 · build " + ver)
    box.setInformativeText(
        "Your personal assistant for macOS — Gemini Live conversation, "
        "Codex execution, and native desktop guidance.\n\n"
        "Maintained by Vijay Raghavan P. Includes third-party code under CC BY-NC 4.0 — see CREDITS.md and LICENSE.\n"
        f"Running from: {PROJECT}")
    box.exec()


def login_item_enabled() -> bool:
    return LAUNCH_AGENT.exists()


def set_login_item(enabled: bool) -> None:
    if enabled:
        app = INSTALLED_APP if INSTALLED_APP.exists() else Path(os.environ.get("THOZHA_APP_BUNDLE", ""))
        LAUNCH_AGENT.parent.mkdir(parents=True, exist_ok=True)
        LAUNCH_AGENT.write_bytes(plistlib.dumps({
            "Label": "com.vijay.thozha3.login",
            "ProgramArguments": ["/usr/bin/open", "-g", str(app)],
            "RunAtLoad": True,
        }))
    else:
        try:
            LAUNCH_AGENT.unlink()
        except FileNotFoundError:
            pass
