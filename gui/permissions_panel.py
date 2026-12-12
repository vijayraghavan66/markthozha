"""Owner-facing risk-based authorization settings and temporary grants."""
from __future__ import annotations

from datetime import datetime

from PyQt6.QtCore import Qt, QTimer
from PyQt6.QtWidgets import (
    QCheckBox, QComboBox, QDialog, QFileDialog, QHBoxLayout, QLabel,
    QListWidget, QListWidgetItem, QMessageBox, QPushButton, QPlainTextEdit,
    QSpinBox, QVBoxLayout, QWidget,
)

from core import authorization
from gui.style import hud_font
from gui.theme import C

_MODE_LABEL = {
    "ask_every_time": "Ask every time",
    "trusted": "Trusted assistant",
    "custom": "Custom permissions",
    "full_access": "Full access (no prompts)",
}


class PermissionsPanel(QDialog):
    def __init__(self, parent=None):
        super().__init__(parent)
        self.setWindowTitle("Permissions")
        self.setModal(True)
        self.setMinimumSize(700, 680)
        self.resize(820, 820)
        self.setStyleSheet(f"QDialog {{ background:{C.BG}; color:{C.TEXT}; }}")
        self._settings = authorization.get_settings()
        layout = QVBoxLayout(self)
        layout.setContentsMargins(18, 16, 18, 14)
        layout.setSpacing(7)

        title = QLabel("PERMISSIONS")
        title.setFont(hud_font(13))
        title.setStyleSheet(f"color:{C.PRI};")
        layout.addWidget(title)
        description = QLabel(
            "Trusted assistant is the default: scoped, low-risk actions run without repeat prompts. "
            "Sensitive actions still ask. macOS TCC, desktop ownership, and Codex sandbox limits "
            "remain independent and cannot be bypassed here. Opening apps does not require "
            "Accessibility; controlling their controls does."
        )
        description.setWordWrap(True)
        description.setFont(hud_font(8))
        description.setStyleSheet(f"color:{C.TEXT_MED};")
        layout.addWidget(description)

        self._mode = QComboBox()
        for mode in authorization.MODES:
            self._mode.addItem(_MODE_LABEL[mode], mode)
        self._mode.setCurrentIndex(max(0, self._mode.findData(self._settings["mode"])))
        layout.addWidget(self._mode)
        self._trusted_summary = QLabel()
        self._trusted_summary.setWordWrap(True)
        self._trusted_summary.setTextFormat(Qt.TextFormat.PlainText)
        self._trusted_summary.setStyleSheet(f"color:{C.TEXT_MED};")
        layout.addWidget(self._trusted_summary)

        self._custom_boxes: dict[str, QCheckBox] = {}
        custom = QWidget()
        custom_layout = QVBoxLayout(custom)
        custom_layout.setContentsMargins(4, 0, 4, 0)
        custom_layout.addWidget(self._label("Custom capability allowlist"))
        for capability, label in authorization.CAPABILITIES.items():
            box = QCheckBox(label)
            box.setChecked(capability in self._settings["custom_capabilities"])
            if capability == "external_communication":
                box.setEnabled(False)
                box.setToolTip("Sensitive communications always need an explicit per-action confirmation.")
            self._custom_boxes[capability] = box
            custom_layout.addWidget(box)
        layout.addWidget(custom)
        self._custom_section = custom

        layout.addWidget(self._label("Trusted applications (one app name per line)"))
        self._trusted_apps = QPlainTextEdit("\n".join(self._settings["trusted_apps"]))
        self._trusted_apps.setMaximumHeight(60)
        layout.addWidget(self._trusted_apps)
        layout.addWidget(self._label("Custom applications (one app name per line)"))
        self._custom_apps = QPlainTextEdit("\n".join(self._settings["custom_apps"]))
        self._custom_apps.setMaximumHeight(60)
        layout.addWidget(self._custom_apps)

        workspace_row = QHBoxLayout()
        self._trusted_workspaces = self._workspace_group(
            "Trusted personal workspaces", self._settings["trusted_workspaces"])
        self._custom_workspaces = self._workspace_group(
            "Custom personal workspaces", self._settings["custom_workspaces"])
        workspace_row.addWidget(self._trusted_workspaces["widget"])
        workspace_row.addWidget(self._custom_workspaces["widget"])
        layout.addLayout(workspace_row)

        layout.addWidget(self._label("Temporary screen-sharing permission"))
        share_row = QHBoxLayout()
        self._provider = QComboBox()
        self._provider.addItem("Codex CLI", "codex_cli")
        self._provider.addItem("Gemini Live", "gemini_live")
        self._purpose = QComboBox()
        self._provider.currentIndexChanged.connect(self._refresh_purposes)
        self._share_app = QPlainTextEdit("screen")
        self._share_app.setMaximumHeight(36)
        self._share_app.setPlaceholderText("Exact app name or screen")
        self._share_minutes = QSpinBox()
        self._share_minutes.setRange(1, 60)
        self._share_minutes.setValue(15)
        self._share_minutes.setSuffix(" min")
        share_row.addWidget(self._provider)
        share_row.addWidget(self._purpose)
        share_row.addWidget(self._share_app)
        share_row.addWidget(self._share_minutes)
        layout.addLayout(share_row)
        share_buttons = QHBoxLayout()
        grant = QPushButton("GRANT FOR THIS SESSION")
        revoke = QPushButton("REVOKE SELECTED")
        revoke_all = QPushButton("REVOKE ALL TEMPORARY")
        grant.clicked.connect(self._grant_screen_sharing)
        revoke.clicked.connect(self._revoke_selected)
        revoke_all.clicked.connect(self._revoke_all)
        share_buttons.addWidget(grant); share_buttons.addWidget(revoke); share_buttons.addWidget(revoke_all)
        layout.addLayout(share_buttons)
        self._active_grants = QListWidget()
        self._active_grants.setMaximumHeight(76)
        layout.addWidget(self._active_grants)

        layout.addWidget(self._label("Input fallback (separate from Thozha Pointer visuals)"))
        from memory.config_manager import get_keyboard_fallback_enabled, get_screen_pointer_fallback_enabled
        self._pointer = QCheckBox("Allow screenshot-coordinate physical pointer actions")
        self._keyboard = QCheckBox("Allow keyboard fallback injection")
        self._pointer.setChecked(get_screen_pointer_fallback_enabled())
        self._keyboard.setChecked(get_keyboard_fallback_enabled())
        layout.addWidget(self._pointer)
        layout.addWidget(self._keyboard)
        layout.addWidget(QLabel("The ghost cursor does not need physical pointer fallback."))

        layout.addWidget(self._label("macOS privacy status (read only; no changes are made here)"))
        self._os_permissions = QLabel(self._os_permission_summary())
        self._os_permissions.setWordWrap(True)
        self._os_permissions.setTextFormat(Qt.TextFormat.PlainText)
        self._os_permissions.setStyleSheet(f"color:{C.TEXT_MED};")
        layout.addWidget(self._os_permissions)

        layout.addWidget(self._label("Recent approval decisions"))
        self._decisions = QListWidget()
        self._decisions.setMaximumHeight(90)
        layout.addWidget(self._decisions)

        footer = QHBoxLayout()
        self._save = QPushButton("SAVE PERMISSIONS")
        close = QPushButton("CLOSE")
        self._save.clicked.connect(self._save_settings)
        close.clicked.connect(self.accept)
        footer.addWidget(self._save); footer.addWidget(close)
        layout.addLayout(footer)

        self._mode.currentIndexChanged.connect(self._refresh_mode)
        self._refresh_mode()
        self._refresh_purposes()
        self._refresh_grants()
        self._refresh_decisions()
        self._timer = QTimer(self)
        self._timer.setInterval(1000)
        self._timer.timeout.connect(self._refresh_grants)
        self._timer.start()

    @staticmethod
    def _label(text: str) -> QLabel:
        label = QLabel(text)
        label.setFont(hud_font(8))
        label.setStyleSheet(f"color:{C.PRI};")
        return label

    @staticmethod
    def _workspace_group(title: str, paths: list[str]) -> dict:
        from PyQt6.QtWidgets import QVBoxLayout
        container = QWidget()
        layout = QVBoxLayout(container)
        layout.setContentsMargins(0, 0, 0, 0)
        label = QLabel(title)
        label.setFont(hud_font(8))
        label.setStyleSheet(f"color:{C.PRI};")
        layout.addWidget(label)
        listing = QListWidget()
        listing.setMaximumHeight(84)
        for path in paths:
            listing.addItem(path)
        layout.addWidget(listing)
        buttons = QHBoxLayout()
        add = QPushButton("ADD FOLDER")
        remove = QPushButton("REMOVE")
        add.clicked.connect(lambda: PermissionsPanel._add_workspace(listing))
        remove.clicked.connect(lambda: PermissionsPanel._remove_workspace(listing))
        buttons.addWidget(add); buttons.addWidget(remove)
        layout.addLayout(buttons)
        return {"widget": container, "list": listing}

    @staticmethod
    def _add_workspace(widget: QListWidget):
        from core.authorization import AuthorizationError, normalize_workspace
        path = QFileDialog.getExistingDirectory(None, "Choose a personal workspace", str(Path.home()))
        if not path:
            return
        try:
            normalized = normalize_workspace(path)
        except AuthorizationError as exc:
            box = QMessageBox(QMessageBox.Icon.Warning, "Workspace not approved", str(exc))
            box.setTextFormat(Qt.TextFormat.PlainText)
            box.exec()
            return
        current = {widget.item(i).text() for i in range(widget.count())}
        if normalized not in current:
            widget.addItem(normalized)

    @staticmethod
    def _remove_workspace(widget: QListWidget):
        row = widget.currentRow()
        if row >= 0:
            widget.takeItem(row)

    def _refresh_mode(self):
        mode = self._mode.currentData()
        self._custom_section.setEnabled(mode == "custom")
        if mode == "trusted":
            caps = ", ".join(authorization.CAPABILITIES[c]
                              for c in sorted(self._settings["trusted_capabilities"]))
            self._trusted_summary.setText("Trusted assistant capabilities: " + caps)
        elif mode == "full_access":
            self._trusted_summary.setText("Every app, every capability and screen sharing with Gemini/Codex run without prompts. Still confirmed: sending messages, shutdown/restart, closing unsaved work, and the camera.")
        elif mode == "ask_every_time":
            self._trusted_summary.setText("Each classified action asks before dispatch. Sensitive actions always keep their dedicated confirmation.")
        else:
            self._trusted_summary.setText("Only checked capabilities and their approved app/workspace scopes run without a per-action prompt.")

    def _refresh_purposes(self):
        provider = self._provider.currentData()
        purposes = {"codex_cli": ["computer_use"],
                    "gemini_live": ["screen_process", "screen_find", "screen_click"]}.get(provider, [])
        old = self._purpose.currentData()
        self._purpose.clear()
        for purpose in purposes:
            self._purpose.addItem(purpose.replace("_", " "), purpose)
        index = self._purpose.findData(old)
        if index >= 0:
            self._purpose.setCurrentIndex(index)

    def _refresh_grants(self):
        self._active_grants.clear()
        for grant in authorization.active_session_grants():
            scope = grant["scope"]
            label = (f"{grant['id']} · {grant['capability']} · "
                     f"{scope.get('provider')} / {scope.get('purpose')} / {scope.get('app')} · "
                     f"{grant['remaining_seconds']} sec")
            item = QListWidgetItem(label)
            item.setData(Qt.ItemDataRole.UserRole, grant["id"])
            self._active_grants.addItem(item)
        if not self._active_grants.count():
            self._active_grants.addItem("No temporary permissions are active.")

    def _refresh_decisions(self):
        self._decisions.clear()
        for row in reversed(authorization.recent_decisions()[-20:]):
            timestamp = datetime.fromtimestamp(float(row.get("at") or 0)).strftime("%H:%M:%S")
            scope = row.get("scope") or {}
            suffix = ", ".join(f"{key}={value}" for key, value in scope.items())
            self._decisions.addItem(
                f"{timestamp} · {row.get('decision')} · {row.get('capability')} · {row.get('title')}"
                + (f" · {suffix}" if suffix else ""))
        if not self._decisions.count():
            self._decisions.addItem("No approval decisions have been recorded yet.")

    def _grant_screen_sharing(self):
        try:
            scope = {"provider": self._provider.currentData(),
                     "purpose": self._purpose.currentData(),
                     "app": " ".join(self._share_app.toPlainText().split()) or "screen"}
            grant = authorization.grant_session(
                "screen_share", scope, int(self._share_minutes.value()) * 60)
        except authorization.AuthorizationError as exc:
            self._show_message(QMessageBox.Icon.Warning, "Permission not granted", str(exc))
            return
        self._refresh_grants()
        self._show_message(QMessageBox.Icon.Information, "Temporary permission active",
                           f"Grant {grant['id']} expires automatically and can be revoked here.")

    def _revoke_selected(self):
        item = self._active_grants.currentItem()
        grant_id = str(item.data(Qt.ItemDataRole.UserRole) or "") if item else ""
        if grant_id:
            authorization.revoke_session_grant(grant_id)
            self._refresh_grants()

    def _revoke_all(self):
        authorization.revoke_all_session_grants()
        self._refresh_grants()

    def _save_settings(self):
        settings = {
            "mode": self._mode.currentData(),
            "trusted_capabilities": sorted(authorization.TRUSTED_DEFAULT_CAPABILITIES),
            "custom_capabilities": [cap for cap, box in self._custom_boxes.items() if box.isChecked()],
            "trusted_apps": self._trusted_apps.toPlainText().splitlines(),
            "custom_apps": self._custom_apps.toPlainText().splitlines(),
            "trusted_workspaces": [self._trusted_workspaces["list"].item(i).text()
                                   for i in range(self._trusted_workspaces["list"].count())],
            "custom_workspaces": [self._custom_workspaces["list"].item(i).text()
                                  for i in range(self._custom_workspaces["list"].count())],
        }
        from memory.config_manager import get_keyboard_fallback_enabled, get_screen_pointer_fallback_enabled
        enabling_pointer = self._pointer.isChecked() and not get_screen_pointer_fallback_enabled()
        enabling_keyboard = self._keyboard.isChecked() and not get_keyboard_fallback_enabled()
        if enabling_pointer or enabling_keyboard:
            enabled = []
            if enabling_pointer:
                enabled.append("screenshot-coordinate physical pointer actions")
            if enabling_keyboard:
                enabled.append("keyboard fallback injection")
            if not self._confirm(
                    "Enable fallback input",
                    "This widens Thozha's ability to send real input to other applications: "
                    + " and ".join(enabled) + ". It is not required for the ghost cursor. Enable it?"):
                return
        try:
            self._settings = authorization.save_settings(settings)
            from memory.config_manager import save_keyboard_fallback_enabled, save_screen_pointer_fallback_enabled
            old_pointer = get_screen_pointer_fallback_enabled()
            old_keyboard = get_keyboard_fallback_enabled()
            save_screen_pointer_fallback_enabled(self._pointer.isChecked())
            save_keyboard_fallback_enabled(self._keyboard.isChecked())
            if old_pointer != self._pointer.isChecked():
                authorization.record_decision(
                    "physical_pointer", {}, "enabled" if self._pointer.isChecked() else "revoked",
                    title="Physical Pointer Fallback")
            if old_keyboard != self._keyboard.isChecked():
                authorization.record_decision(
                    "keyboard_fallback", {}, "enabled" if self._keyboard.isChecked() else "revoked",
                    title="Keyboard Fallback")
        except (authorization.AuthorizationError, OSError) as exc:
            self._show_message(QMessageBox.Icon.Warning, "Permissions not saved", str(exc))
            return
        self._refresh_mode()
        self._refresh_decisions()
        self._show_message(QMessageBox.Icon.Information, "Permissions saved",
                           "OS privacy grants and Codex sandbox limits were not changed.")

    def _os_permission_summary(self) -> str:
        try:
            from core.platform_support import macos_permissions
            permissions = macos_permissions()
        except Exception:
            return "macOS permissions: status unavailable."
        def show(value):
            return "Granted" if value is True else "Not granted" if value is False else "Unknown"
        return (f"Accessibility: {show(permissions['accessibility'])} · "
                f"Screen Recording: {show(permissions['screen_recording'])} · "
                f"Microphone: {show(permissions['microphone'])}")

    def _show_message(self, icon, title, text):
        box = QMessageBox(icon, title, str(text), QMessageBox.StandardButton.Ok, self)
        box.setTextFormat(Qt.TextFormat.PlainText)
        box.exec()

    def _confirm(self, title: str, text: str) -> bool:
        box = QMessageBox(QMessageBox.Icon.Warning, title, str(text),
                          QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                          self)
        box.setTextFormat(Qt.TextFormat.PlainText)
        box.setDefaultButton(QMessageBox.StandardButton.No)
        return box.exec() == QMessageBox.StandardButton.Yes
