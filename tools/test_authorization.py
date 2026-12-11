"""Risk-policy modes, exact scopes, session grants, and action dispatch gating."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from core import authorization
from core.action_loader import ActionRecord, ActionRegistry
from actions.computer_control import computer_control


class AuthorizationPolicyTests(unittest.TestCase):
    def _config(self, mode="trusted", **fields):
        policy = {"mode": mode}
        policy.update(fields)
        return patch("memory.config_manager.load_api_keys",
                     return_value={"authorization_policy": policy})

    def test_full_access_allows_everything_and_announces_sharing(self):
        notices = []
        authorization.bind_share_notice(notices.append)
        try:
            with self._config("full_access"), patch("memory.config_manager.update_config"):
                self.assertTrue(authorization.is_allowed(
                    "external_communication", {"app": "WhatsApp"}, sensitive=True))
                self.assertTrue(authorization.is_allowed("native_accessibility", {"app": "Chrome"}))
                cam = {"provider": "gemini_live", "purpose": "screen_process", "app": "camera"}
                self.assertTrue(authorization.has_session_grant("screen_share", cam))
                authorization.record_decision("screen_share", cam, "session_grant_used")
            self.assertEqual(notices, ["Shared a camera frame with Gemini"])
        finally:
            authorization.bind_share_notice(None)

    def test_trusted_mode_allows_safe_actions_but_scopes_native_control(self):
        with self._config():
            self.assertTrue(authorization.is_allowed("application_launch", {"app": "Calculator"}))
            self.assertTrue(authorization.is_allowed("public_repo_research"))
            self.assertTrue(authorization.is_allowed("background_subagents"))
            self.assertTrue(authorization.is_allowed("calculator_ax", {"app": "Calculator"}))
            self.assertFalse(authorization.is_allowed("native_accessibility", {"app": "Chrome"}))
            self.assertFalse(authorization.is_allowed("screen_share", {
                "provider": "codex_cli", "purpose": "computer_use", "app": "screen"}))

    def test_ask_every_time_overrides_persistent_and_session_grants(self):
        with patch("core.authorization.record_decision"):
            grant = authorization.grant_session(
                "screen_share", {"provider": "codex_cli", "purpose": "computer_use", "app": "screen"}, 120)
        try:
            with self._config("ask_every_time", custom_capabilities=["application_launch"]):
                self.assertFalse(authorization.is_allowed("application_launch", {"app": "Calculator"}))
                self.assertFalse(authorization.has_session_grant("screen_share", grant["scope"]))
        finally:
            authorization.revoke_session_grant(grant["id"])

    def test_custom_mode_requires_both_capability_and_scope(self):
        with self._config("custom", custom_capabilities=["native_accessibility"],
                          custom_apps=["TextEdit"]):
            self.assertTrue(authorization.is_allowed("native_accessibility", {"app": "TextEdit"}))
            self.assertFalse(authorization.is_allowed("native_accessibility", {"app": "Calculator"}))
            self.assertFalse(authorization.is_allowed("application_launch", {"app": "TextEdit"}))

    def test_session_screen_grant_is_exact_expiring_and_revocable(self):
        with self._config("trusted"), patch("core.authorization.record_decision"):
            scope = {"provider": "codex_cli", "purpose": "computer_use", "app": "Calculator"}
            grant = authorization.grant_session("screen_share", scope, 60)
            self.assertTrue(authorization.has_session_grant("screen_share", scope))
            self.assertFalse(authorization.has_session_grant(
                "screen_share", {**scope, "app": "TextEdit"}))
            self.assertTrue(authorization.revoke_session_grant(grant["id"]))
            grant = authorization.grant_session("screen_share", scope, 60)
            with patch("core.authorization.time.monotonic", return_value=grant["expires"] + 1):
                self.assertFalse(authorization.has_session_grant("screen_share", scope))
            self.assertFalse(authorization.active_session_grants())

    def test_camera_or_unknown_screenshot_scope_cannot_receive_a_timed_grant(self):
        with patch("core.authorization.record_decision"), self.assertRaisesRegex(
                authorization.AuthorizationError, "camera sharing"):
            authorization.grant_session("screen_share", {
                "provider": "gemini_live", "purpose": "screen_process", "app": "camera"}, 60)
        with self.assertRaisesRegex(authorization.AuthorizationError, "exact screen-sharing"):
            authorization.grant_session("screen_share", {
                "provider": "gemini_live", "purpose": "screen_record_everything", "app": "screen"}, 60)

    def test_workspace_scope_is_limited_to_approved_personal_root(self):
        with tempfile.TemporaryDirectory(dir=Path.home()) as directory:
            root = Path(directory)
            inside = root / "project"
            inside.mkdir()
            outside = Path.home() / "Downloads" / "other-project"
            with self._config("trusted", trusted_capabilities=["workspace_edit"],
                              trusted_workspaces=[str(root)]):
                self.assertTrue(authorization.is_allowed(
                    "workspace_edit", {"workspace": str(inside)}))
                self.assertFalse(authorization.is_allowed(
                    "workspace_edit", {"workspace": str(outside)}))

    def test_launch_uses_trusted_default_but_ask_mode_parks_action(self):
        calls = []
        record = ActionRecord(name="open_app", handler=lambda **kw: calls.append(kw) or "status=done",
                              valid=True)
        registry = ActionRegistry({"open_app": record}, logger=lambda _msg: None)
        with self._config("trusted"), patch("core.authorization.record_decision"):
            self.assertEqual(registry.run("open_app", {"app_name": "Calculator"}), "status=done")
        self.assertEqual(len(calls), 1)

        calls.clear()
        pending = {}
        with self._config("ask_every_time"), patch("core.authorization.record_decision"), patch(
                "core.confirm.request", side_effect=lambda **kw: pending.update(kw) or "pending"):
            self.assertEqual(registry.run("open_app", {"app_name": "Calculator"}), "pending")
        self.assertEqual(calls, [])
        self.assertEqual(pending["authorization_scope"]["capability"], "application_launch")
        self.assertEqual(pending["run"](), "status=done")
        self.assertEqual(len(calls), 1)

    def test_natural_calculator_request_is_trusted_local_ax_not_screen_sharing(self):
        with self._config():
            requirement = authorization.action_requirement("computer_control", {
                "action": "computer_use",
                "text": "Open Calculator and calculate 27 * 13",
            })
            self.assertEqual(requirement["capability"], "calculator_ax")
            self.assertFalse(authorization.authorization_required(requirement))
            self.assertNotEqual(requirement["capability"], "screen_share")

    def test_bare_calculation_uses_frontmost_calculator_for_local_ax(self):
        with self._config(), patch("core.authorization.frontmost_app_name",
                                   return_value="Calculator"):
            requirement = authorization.action_requirement("computer_control", {
                "action": "computer_use", "text": "Calculate 27 times 13"})
            self.assertEqual(requirement["capability"], "calculator_ax")
            self.assertEqual(requirement["scope"], {"app": "Calculator"})
            self.assertFalse(authorization.authorization_required(requirement))

    def test_bare_calculation_does_not_borrow_another_foreground_app(self):
        with patch("core.authorization.frontmost_app_name", return_value="TextEdit"):
            requirement = authorization.action_requirement("computer_control", {
                "action": "computer_use", "text": "Calculate 27 times 13"})
        self.assertIsNone(requirement)

    def test_trusted_focused_text_edit_type_does_not_request_confirmation(self):
        from core import native_desktop

        record = ActionRecord(name="computer_control", handler=computer_control, valid=True)
        registry = ActionRegistry({"computer_control": record}, logger=lambda _msg: None)
        player = SimpleNamespace(on_interrupt=lambda: None,
                                 show_pointer_event=lambda *_args: None)
        with self._config(), patch.object(native_desktop.sys, "platform", "linux"), \
                patch("core.authorization.frontmost_app_name", return_value="TextEdit"), \
                patch("actions.computer_control._get_os", return_value="mac"), \
                patch("core.screenview.look", return_value=SimpleNamespace(
                    pid=4242, source="ax", degraded=False)), \
                patch("core.screenact.accessibility_type_text",
                      return_value=SimpleNamespace(ok=True, error="")) as ax_type, \
                patch("core.confirm.request",
                      side_effect=AssertionError("trusted TextEdit action needs no prompt")):
            result = registry.run("computer_control", {
                "action": "type", "text": "Harmless sample sentence"}, {"player": player})
        self.assertIn("native Accessibility", result)
        self.assertEqual(ax_type.call_args.args, ("Harmless sample sentence",))
        self.assertEqual(ax_type.call_args.kwargs["pid"], 4242)

    def test_sensitive_message_never_uses_trusted_auto_allow(self):
        pending = {}
        record = ActionRecord(name="send_message", handler=Mock(return_value="sent"), valid=True)
        registry = ActionRegistry({"send_message": record}, logger=lambda _msg: None)
        with self._config("trusted"), patch("core.authorization.record_decision"), patch(
                "core.confirm.request", side_effect=lambda **kw: pending.update(kw) or "pending"):
            result = registry.run("send_message", {
                "platform": "Signal", "receiver": "Alex", "message_text": "Hello"})
        self.assertEqual(result, "pending")
        self.assertIn("Message:\nHello", pending["detail"])
        record.handler.assert_not_called()

    def test_exact_temporary_screen_grant_suppresses_only_matching_transfer_prompt(self):
        scope = authorization.screen_share_scope(
            "screen_find", {"action": "screen_find", "description": "button"})
        with patch("core.authorization.record_decision"), patch(
                "actions.computer_control._screen_find", return_value=(20, 30)), patch(
                "core.confirm.request", side_effect=AssertionError("exact session grant should apply")):
            grant = authorization.grant_session("screen_share", scope, 60)
            try:
                result = computer_control({"action": "screen_find", "description": "button"})
            finally:
                authorization.revoke_session_grant(grant["id"])
        self.assertEqual(result, "20,30")

    def test_ask_every_time_mode_ignores_temporary_screen_grant(self):
        scope = authorization.screen_share_scope(
            "screen_find", {"action": "screen_find", "description": "button"})
        pending = {}
        with patch("core.authorization.record_decision"), \
                patch("memory.config_manager.load_api_keys", return_value={
                    "authorization_policy": {"mode": "ask_every_time"}}), \
                patch("actions.computer_control._screen_find", side_effect=AssertionError("captured before approval")), \
                patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=lambda **kw: pending.update(kw) or "pending"):
            grant = authorization.grant_session("screen_share", scope, 60)
            try:
                result = computer_control({"action": "screen_find", "description": "button"})
            finally:
                authorization.revoke_session_grant(grant["id"])
        self.assertEqual(result, "pending")
        self.assertIn("screen context", pending["title"].lower())


if __name__ == "__main__":
    unittest.main()
