"""Owner-facing USB companion controls. Merely constructing this panel is inert."""
from __future__ import annotations

import json
from datetime import datetime, timezone

from PyQt6.QtCore import Qt, QTimer, pyqtSignal
from PyQt6.QtGui import QFont, QImage, QPixmap
from PyQt6.QtWidgets import (
    QApplication, QFrame, QHBoxLayout, QLabel, QMessageBox, QPushButton, QScrollArea,
    QSizePolicy, QVBoxLayout, QWidget,
)

from gui.theme import C
from gui.style import px_font
from gui.widgets import HoloPanel, IconButton


class CompanionPanel(QWidget):
    """Small owner panel for explicitly starting and managing USB pairing.

    The callbacks are the only runtime interface; the panel never imports the
    pairing authority, opens a listener, or reads device credentials itself.
    """

    dismissRequested = pyqtSignal()

    def __init__(self, *, start_runtime, stop_runtime, get_runtime,
                 confirm_development=None, parent=None):
        super().__init__(parent)
        self._start_runtime = start_runtime
        self._stop_runtime = stop_runtime
        self._get_runtime = get_runtime
        self._confirm_development_cb = confirm_development or self._confirm_development_dialog
        self._payload: dict | None = None
        self._pending_signature = None
        self._devices_signature = None
        self.setMinimumSize(620, 470)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self.setStyleSheet(f"""
            CompanionPanel {{
                background: {C.PANEL};
                border: 1px solid {C.BORDER_B};
                border-radius: 16px;
            }}
        """)

        root = QVBoxLayout(self)
        root.setContentsMargins(16, 14, 16, 16)
        root.setSpacing(12)

        header = QHBoxLayout()
        title = QLabel("ANDROID COMPANION")
        title.setFont(px_font(13, weight=QFont.Weight.Bold, spacing=0.8))
        title.setStyleSheet(f"color: {C.TEXT}; background: transparent;")
        header.addWidget(title)
        header.addStretch(1)
        self._state = QLabel("USB LOOPBACK · OFF")
        self._state.setFont(px_font(10, weight=QFont.Weight.Bold, mono=True))
        self._state.setStyleSheet(f"color: {C.TEXT_DIM}; background: transparent;")
        header.addWidget(self._state)
        close = IconButton("close", 24)
        close.setToolTip("Close companion panel")
        close.clicked.connect(self.dismissRequested.emit)
        header.addWidget(close)
        root.addLayout(header)

        subtitle = QLabel(
            "Pair over USB with a signed, one-use invitation. The local listener stays off until you enable it."
        )
        subtitle.setWordWrap(True)
        subtitle.setFont(px_font(10))
        subtitle.setStyleSheet(f"color: {C.TEXT_MED}; background: transparent;")
        root.addWidget(subtitle)

        content = QHBoxLayout()
        content.setSpacing(14)
        root.addLayout(content, 1)

        left = QVBoxLayout()
        left.setSpacing(8)
        content.addLayout(left, 3)

        self._toggle = QPushButton("Enable USB pairing")
        self._toggle.setFixedHeight(36)
        self._toggle.setCursor(Qt.CursorShape.PointingHandCursor)
        self._toggle.setFont(px_font(10, weight=QFont.Weight.Bold))
        self._toggle.setStyleSheet(f"""
            QPushButton {{ color: {C.WHITE}; background: {C.PRI_DIM}; border: 0;
                          border-radius: 9px; padding: 0 12px; }}
            QPushButton:hover {{ background: {C.PRI}; }}
            QPushButton:disabled {{ color: {C.TEXT_DIM}; background: {C.PANEL2}; }}
        """)
        self._toggle.clicked.connect(self._toggle_runtime)
        left.addWidget(self._toggle)

        self._hint = QLabel(
            "USB only · loopback listener · no Wi-Fi or public access.\n"
            "For ADB USB, run: adb reverse tcp:8765 tcp:8765"
        )
        self._hint.setWordWrap(True)
        self._hint.setFont(px_font(9, mono=False))
        self._hint.setStyleSheet(f"color: {C.TEXT_DIM}; background: transparent;")
        left.addWidget(self._hint)

        self._pending_panel, self._pending_layout = self._list_panel("PENDING APPROVAL")
        left.addWidget(self._pending_panel, 1)
        self._devices_panel, self._devices_layout = self._list_panel("PAIRED DEVICES")
        left.addWidget(self._devices_panel, 1)

        right = QVBoxLayout()
        right.setSpacing(8)
        content.addLayout(right, 2)
        self._qr = QLabel("Enable USB pairing to create a signed QR invitation.")
        self._qr.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._qr.setMinimumSize(210, 210)
        self._qr.setMaximumSize(280, 280)
        self._qr.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        self._qr.setWordWrap(True)
        self._qr.setStyleSheet(f"""
            QLabel {{ color: {C.TEXT_DIM}; background: {C.DARK};
                      border: 1px solid {C.BORDER}; border-radius: 12px; padding: 10px; }}
        """)
        right.addWidget(self._qr, 1)
        self._qr_hint = QLabel("No persistent device token is stored in the QR.")
        self._qr_hint.setWordWrap(True)
        self._qr_hint.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._qr_hint.setFont(px_font(9))
        self._qr_hint.setStyleSheet(f"color: {C.TEXT_DIM}; background: transparent;")
        right.addWidget(self._qr_hint)
        self._new_invite = QPushButton("Create new invitation")
        self._new_invite.setFixedHeight(30)
        self._new_invite.setEnabled(False)
        self._new_invite.clicked.connect(self._create_invitation)
        self._new_invite.setStyleSheet(f"""
            QPushButton {{ color: {C.PRI}; background: transparent; border: 1px solid {C.BORDER_B};
                          border-radius: 8px; padding: 0 8px; }}
            QPushButton:hover {{ border-color: {C.PRI}; }}
            QPushButton:disabled {{ color: {C.TEXT_DIM}; border-color: {C.BORDER}; }}
        """)
        right.addWidget(self._new_invite)

        self._timer = QTimer(self)
        self._timer.setInterval(1600)
        self._timer.timeout.connect(self.refresh)
        self._timer.start()
        self.refresh()

    def _list_panel(self, title: str):
        panel = HoloPanel(title, "")
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        scroll.setStyleSheet(f"QScrollArea {{ background: transparent; border: none; }}")
        body = QWidget()
        body.setStyleSheet("background: transparent;")
        layout = QVBoxLayout(body)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(5)
        layout.addStretch(1)
        scroll.setWidget(body)
        panel.body.addWidget(scroll)
        panel.setMinimumHeight(108)
        return panel, layout

    @staticmethod
    def _clear_layout(layout):
        while layout.count() > 1:
            item = layout.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.deleteLater()

    def _runtime(self):
        try:
            return self._get_runtime()
        except Exception:
            return None

    def _toggle_runtime(self):
        runtime = self._runtime()
        if runtime is not None:
            self._stop_runtime()
            self._payload = None
            self._pending_signature = self._devices_signature = None
            self.refresh()
            return
        self._toggle.setEnabled(False)
        self._toggle.setText("Starting local listener…")
        try:
            runtime = self._start_runtime()
            if runtime is None:
                raise RuntimeError("runtime did not start")
            self._payload = runtime.create_invitation()
            self._render_qr()
        except Exception as exc:
            self._payload = None
            self._qr.setPixmap(QPixmap())
            self._qr.setText(f"Could not start USB pairing ({type(exc).__name__}).")
        finally:
            self._toggle.setEnabled(True)
            self.refresh()

    def _create_invitation(self):
        runtime = self._runtime()
        if runtime is None:
            return
        try:
            self._payload = runtime.create_invitation()
            self._render_qr()
        except Exception as exc:
            self._qr.setPixmap(QPixmap())
            self._qr.setText(f"Could not create invitation ({type(exc).__name__}).")

    def _render_qr(self):
        if not self._payload:
            return
        payload = json.dumps(self._payload, separators=(",", ":"), ensure_ascii=False)
        try:
            import qrcode
            image = qrcode.make(payload).convert("RGB")
            width, height = image.size
            raw = image.tobytes("raw", "RGB")
            qimage = QImage(raw, width, height, 3 * width, QImage.Format.Format_RGB888).copy()
            pixmap = QPixmap.fromImage(qimage)
            self._qr.setText("")
            self._qr.setPixmap(pixmap.scaled(
                self._qr.size(), Qt.AspectRatioMode.KeepAspectRatio,
                Qt.TransformationMode.FastTransformation,
            ))
            self._qr_hint.setText("Scan with the Android companion. The Mac must approve the device.")
        except Exception:
            self._qr.setPixmap(QPixmap())
            self._qr.setText("QR generation is unavailable. Copy the signed invitation payload.")
        self._payload_text = payload

    def refresh(self):
        runtime = self._runtime()
        enabled = runtime is not None
        self._state.setText("USB LOOPBACK · ON" if enabled else "USB LOOPBACK · OFF")
        self._state.setStyleSheet(
            f"color: {C.GREEN if enabled else C.TEXT_DIM}; background: transparent;"
        )
        self._toggle.setText("Disable USB pairing" if enabled else "Enable USB pairing")
        self._new_invite.setEnabled(enabled)
        if not enabled:
            self._pending_signature = self._devices_signature = None
            self._clear_layout(self._pending_layout)
            self._clear_layout(self._devices_layout)
            self._add_empty(self._pending_layout, "Pairing is off.")
            self._add_empty(self._devices_layout, "Paired device records are retained while off.")
            if self._payload is None:
                self._qr.setPixmap(QPixmap())
                self._qr.setText("Enable USB pairing to create a signed QR invitation.")
            return
        try:
            pending = runtime.pending_devices()
            devices = runtime.devices()
        except Exception:
            pending, devices = [], []
        pending_sig = tuple((r.get("invitation_id"), r.get("device_name"),
                             r.get("device_fingerprint")) for r in pending)
        if pending_sig != self._pending_signature:
            self._pending_signature = pending_sig
            self._render_pending(runtime, pending)
        devices_sig = tuple((r.get("device_id"), r.get("device_name"),
                             r.get("device_fingerprint"), r.get("revoked"), r.get("expires_at"),
                             tuple(r.get("scopes") or ()))
                            for r in devices)
        if devices_sig != self._devices_signature:
            self._devices_signature = devices_sig
            self._render_devices(runtime, devices)

    def _add_empty(self, layout, text: str):
        label = QLabel(text)
        label.setWordWrap(True)
        label.setFont(px_font(9))
        label.setStyleSheet(f"color: {C.TEXT_DIM}; background: transparent;")
        layout.insertWidget(0, label)

    def _render_pending(self, runtime, pending):
        self._clear_layout(self._pending_layout)
        if not pending:
            self._add_empty(self._pending_layout, "No device is waiting for approval.")
            return
        for row in pending:
            line = QFrame()
            line.setStyleSheet(f"QFrame {{ background: {C.PANEL2}; border-radius: 8px; }}")
            h = QHBoxLayout(line)
            h.setContentsMargins(8, 6, 8, 6)
            name = QLabel(f"{row.get('device_name', 'Android device')}\n{row.get('device_fingerprint', '')}")
            name.setWordWrap(True)
            name.setFont(px_font(9))
            name.setStyleSheet(f"color: {C.TEXT}; background: transparent;")
            h.addWidget(name, 1)
            approve = QPushButton("Approve")
            approve.clicked.connect(lambda _=False, inv=row["invitation_id"]: self._decide(runtime, inv, True))
            reject = QPushButton("Reject")
            reject.clicked.connect(lambda _=False, inv=row["invitation_id"]: self._decide(runtime, inv, False))
            for button in (approve, reject):
                button.setFixedHeight(26)
                button.setCursor(Qt.CursorShape.PointingHandCursor)
                button.setStyleSheet(f"color: {C.TEXT}; background: transparent; border: 1px solid {C.BORDER_B}; border-radius: 6px; padding: 0 7px;")
                h.addWidget(button)
            self._pending_layout.insertWidget(self._pending_layout.count() - 1, line)

    def _decide(self, runtime, invitation_id: str, approved: bool):
        try:
            result = runtime.approve(invitation_id) if approved else runtime.reject(invitation_id)
            self._qr_hint.setText(
                "Approved. The phone can now claim its credential." if approved
                else "Device rejected. The invitation cannot be reused."
            )
            if approved and self._payload and self._payload.get("invitation_id") == invitation_id:
                self._payload = None
                self._qr.setPixmap(QPixmap())
                self._qr.setText("Invitation approved. The phone is completing its claim.")
        except Exception as exc:
            self._qr_hint.setText(f"Approval failed ({type(exc).__name__}).")
        self.refresh()

    def _render_devices(self, runtime, devices):
        self._clear_layout(self._devices_layout)
        if not devices:
            self._add_empty(self._devices_layout, "No paired devices yet.")
            return
        for row in devices:
            line = QFrame()
            line.setStyleSheet(f"QFrame {{ background: {C.PANEL2}; border-radius: 8px; }}")
            h = QHBoxLayout(line)
            h.setContentsMargins(8, 6, 8, 6)
            active = self._device_is_active(row)
            state = "REVOKED" if row.get("revoked") else ("PAIRED" if active else "EXPIRED")
            scopes = {"assistant", *(str(scope).strip().lower() for scope in row.get("scopes", []))}
            scope_text = ", ".join(sorted(scope.replace("_", " ").title() for scope in scopes))
            details = QLabel(
                f"{row.get('device_name', 'Android device')} · {state}\n"
                f"Scopes: {scope_text}\n"
                f"{row.get('device_fingerprint', '')} · expires {str(row.get('expires_at', ''))[:16]}"
            )
            details.setWordWrap(True)
            details.setFont(px_font(9))
            details.setStyleSheet(f"color: {C.TEXT}; background: transparent;")
            h.addWidget(details, 1)
            if active:
                development_granted = "development" in scopes
                development = QPushButton(
                    "Revoke Development" if development_granted else "Grant Development"
                )
                development.setFixedHeight(26)
                development.setCursor(Qt.CursorShape.PointingHandCursor)
                development.setStyleSheet(
                    f"color: {C.ACC2 if not development_granted else C.TEXT}; background: transparent; "
                    f"border: 1px solid {C.BORDER_B}; border-radius: 6px; padding: 0 7px;"
                )
                development.setToolTip(
                    "Remove the elevated development scope from this paired device."
                    if development_granted else
                    "Grant this paired device the separate development capability."
                )
                development.clicked.connect(
                    lambda _=False, did=row["device_id"], name=row.get("device_name", "Android device"),
                           granted=development_granted:
                    self._set_development(runtime, did, name, not granted)
                )
                h.addWidget(development)
                revoke = QPushButton("Revoke")
                revoke.setFixedHeight(26)
                revoke.setCursor(Qt.CursorShape.PointingHandCursor)
                revoke.setStyleSheet(f"color: {C.RED}; background: transparent; border: 1px solid {C.BORDER_B}; border-radius: 6px; padding: 0 7px;")
                revoke.clicked.connect(lambda _=False, did=row["device_id"]: self._revoke(runtime, did))
                h.addWidget(revoke)
            self._devices_layout.insertWidget(self._devices_layout.count() - 1, line)

    @staticmethod
    def _device_is_active(row: dict) -> bool:
        if row.get("revoked"):
            return False
        try:
            expiry = datetime.fromisoformat(str(row.get("expires_at") or "").replace("Z", "+00:00"))
            if expiry.tzinfo is None:
                expiry = expiry.replace(tzinfo=timezone.utc)
            return expiry > datetime.now(timezone.utc)
        except (TypeError, ValueError):
            return False

    def _confirm_development_dialog(self, name: str) -> bool:
        answer = QMessageBox.question(
            self,
            "Grant development access?",
            f"Grant {name} the separate development capability? This is independent of pairing approval.",
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.No,
        )
        return answer == QMessageBox.StandardButton.Yes

    def _set_development(self, runtime, device_id: str, name: str, enabled: bool):
        try:
            if enabled:
                if not self._confirm_development(name):
                    return
                runtime.grant_development(device_id)
                self._qr_hint.setText(f"Development access granted to {name}.")
            else:
                runtime.revoke_development(device_id)
                self._qr_hint.setText(f"Development access revoked from {name}.")
        except Exception as exc:
            self._qr_hint.setText(f"Development scope update failed ({type(exc).__name__}).")
        self.refresh()

    def _confirm_development(self, name: str) -> bool:
        return bool(self._confirm_development_cb(name))

    def _revoke(self, runtime, device_id: str):
        try:
            runtime.revoke_device(device_id)
            self._qr_hint.setText("Device credential revoked.")
        except Exception as exc:
            self._qr_hint.setText(f"Revocation failed ({type(exc).__name__}).")
        self.refresh()
