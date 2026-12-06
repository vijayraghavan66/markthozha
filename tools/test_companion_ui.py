"""The Companion panel remains inert until an explicit owner click."""
from __future__ import annotations

import unittest
from datetime import datetime, timedelta, timezone

from PyQt6.QtWidgets import QApplication, QPushButton

from gui.companion_panel import CompanionPanel


class _Runtime:
    def __init__(self):
        self.closed = False
        future = (datetime.now(timezone.utc) + timedelta(days=1)).isoformat()
        past = (datetime.now(timezone.utc) - timedelta(days=1)).isoformat()
        self._devices = [
            {"device_id": "a" * 32, "device_name": "Active phone",
             "device_fingerprint": "SHA256:aaaa", "expires_at": future,
             "revoked": False, "scopes": ["assistant"]},
            {"device_id": "b" * 32, "device_name": "Revoked phone",
             "device_fingerprint": "SHA256:bbbb", "expires_at": future,
             "revoked": True, "scopes": ["assistant"]},
            {"device_id": "c" * 32, "device_name": "Expired phone",
             "device_fingerprint": "SHA256:cccc", "expires_at": past,
             "revoked": False, "scopes": ["assistant"]},
        ]
        self.granted = []
        self.development_revoked = []

    def create_invitation(self):
        return {"protocol": "test", "server_url": "http://127.0.0.1:8765"}

    def pending_devices(self):
        return []

    def devices(self):
        return self._devices

    def grant_development(self, device_id):
        row = next(row for row in self._devices if row["device_id"] == device_id)
        if row["revoked"]:
            raise ValueError("revoked device")
        row["scopes"].append("development")
        self.granted.append(device_id)
        return True

    def revoke_development(self, device_id):
        row = next(row for row in self._devices if row["device_id"] == device_id)
        row["scopes"] = [scope for scope in row["scopes"] if scope != "development"]
        self.development_revoked.append(device_id)
        return True

    def close(self):
        self.closed = True


class CompanionPanelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])

    def test_listener_starts_only_after_enable_and_stops_on_disable(self):
        state = {"runtime": None, "starts": 0}
        confirmations = []

        def start():
            state["starts"] += 1
            state["runtime"] = _Runtime()
            return state["runtime"]

        def stop():
            runtime = state["runtime"]
            if runtime:
                runtime.close()
            state["runtime"] = None

        panel = CompanionPanel(start_runtime=start, stop_runtime=stop,
                               get_runtime=lambda: state["runtime"],
                               confirm_development=lambda name: confirmations.append(name) or True)
        self.assertEqual(state["starts"], 0)
        self.assertEqual(panel._state.text(), "USB LOOPBACK · OFF")

        panel._toggle.click()
        self.assertEqual(state["starts"], 1)
        self.assertEqual(panel._state.text(), "USB LOOPBACK · ON")
        self.assertTrue(panel._new_invite.isEnabled())

        runtime = state["runtime"]
        buttons = panel.findChildren(QPushButton)
        grant = next(button for button in buttons if button.text() == "Grant Development")
        self.assertEqual(sum(button.text() == "Grant Development" for button in buttons), 1)
        grant.click()
        self.assertEqual(runtime.granted, ["a" * 32])
        self.assertEqual(confirmations, ["Active phone"])
        buttons = panel.findChildren(QPushButton)
        revoke_scope = next(button for button in buttons if button.text() == "Revoke Development")
        revoke_scope.click()
        self.assertEqual(runtime.development_revoked, ["a" * 32])

        panel._toggle.click()
        self.assertTrue(runtime.closed)
        self.assertEqual(panel._state.text(), "USB LOOPBACK · OFF")
        self.assertFalse(panel._new_invite.isEnabled())
        panel._timer.stop()
        panel.close()

    def test_signed_invitation_renders_as_a_scannable_qr(self):
        runtime = _Runtime()
        panel = CompanionPanel(start_runtime=lambda: runtime, stop_runtime=runtime.close,
                               get_runtime=lambda: runtime)
        panel._create_invitation()
        self.app.processEvents()
        self.assertIsNotNone(panel._qr.pixmap())
        self.assertFalse(panel._qr.pixmap().isNull())
        self.assertIn("server_url", panel._payload)
        panel._timer.stop()
        panel.close()


if __name__ == "__main__":
    unittest.main()
