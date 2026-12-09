"""Consent, scope, expiry, privacy, and draft generation for Teach Mode."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from core.teach_mode import (
    TeachModeError, TeachSession, TargetApplication, create_observed_skill_draft,
)
from core.workflows import WorkflowStore


class Clock:
    def __init__(self):
        self.value = 50.0

    def __call__(self):
        return self.value


class FakeObserver:
    def __init__(self, *_args):
        self.started = False
        self.stopped = False

    def start(self):
        self.started = True

    def stop(self):
        self.stopped = True


class TeachModeTests(unittest.TestCase):
    def setUp(self):
        self.clock = Clock()
        self.observers = []

        def factory(*args):
            observer = FakeObserver(*args)
            self.observers.append(observer)
            return observer

        self.session = TeachSession(clock=self.clock, observer_factory=factory)
        self.targets = [TargetApplication("com.apple.calculator", "Calculator"),
                        TargetApplication("com.apple.textedit", "TextEdit")]

    def start(self, **kwargs):
        with patch("core.teach_mode.platform.system", return_value="Darwin"):
            self.session.start(self.targets, owner_authorized=True, **kwargs)

    def test_start_requires_explicit_owner_authorization(self):
        with patch("core.teach_mode.platform.system", return_value="Darwin"):
            with self.assertRaisesRegex(TeachModeError, "authorize"):
                self.session.start(self.targets, owner_authorized=False)
        self.assertEqual(self.session.state, "stopped")
        self.assertEqual(self.observers, [])

    def test_sensitive_app_and_out_of_range_duration_are_refused(self):
        with patch("core.teach_mode.platform.system", return_value="Darwin"):
            with self.assertRaisesRegex(TeachModeError, "browsers"):
                self.session.start([TargetApplication("com.google.chrome", "Chrome")],
                                   owner_authorized=True)
            with self.assertRaisesRegex(TeachModeError, "duration"):
                self.session.start(self.targets, owner_authorized=True, duration_seconds=900)
        self.assertEqual(self.observers, [])

    def test_capture_is_bounded_local_semantic_metadata_only(self):
        self.start()
        event = self.session.record(
            "AXMenuItemSelected", "com.apple.calculator", role="AXMenuItem",
            label="Clear")
        skipped = self.session.record(
            "AXMenuItemSelected", "com.apple.calculator", role="AXMenuItem",
            label="My private document 123456")
        self.assertTrue(event)
        self.assertTrue(skipped)
        rows = self.session.events_snapshot()
        self.assertEqual(rows[0]["control"], "clear")
        self.assertEqual(rows[1]["control"], "")
        self.assertNotIn("value", rows[0])
        self.assertNotIn("title", rows[0])
        self.assertTrue(self.observers[0].started)

    def test_secure_fields_and_dialogs_stop_without_recording_the_target(self):
        self.start()
        self.assertFalse(self.session.record(
            "AXFocusedUIElementChanged", "com.apple.textedit",
            role="AXTextField", subrole="AXSecureTextField", label="secret"))
        self.assertEqual(self.session.state, "stopped")
        self.assertEqual(self.session.events_snapshot(), [])
        self.assertTrue(self.observers[0].stopped)

    def test_secure_role_is_rejected_even_without_secure_subrole(self):
        self.start()
        self.assertFalse(self.session.record(
            "AXFocusedUIElementChanged", "com.apple.textedit",
            role="AXSecureTextField", subrole="", label="secret"))
        self.assertEqual(self.session.state, "stopped")
        self.assertEqual(self.session.events_snapshot(), [])

    def test_unknown_application_scope_stops_observation(self):
        self.start()
        self.assertFalse(self.session.record(
            "AXApplicationActivated", "com.example.unapproved", role="application"))
        self.assertEqual(self.session.state, "stopped")
        self.assertEqual(self.session.events_snapshot(), [])

    def test_session_expires_and_discards_events_for_review_on_request(self):
        self.start(duration_seconds=30)
        self.session.record("AXApplicationActivated", "com.apple.calculator")
        self.clock.value += 31
        self.assertEqual(self.session.state, "expired")
        self.assertEqual(self.session.status()["event_count"], 1)
        rows = self.session.take_review_events()
        self.assertEqual(len(rows), 1)
        self.assertEqual(self.session.events_snapshot(), [])

    def test_only_observed_app_activation_becomes_disabled_typed_draft(self):
        self.start()
        rows = [
            {"event": "AXApplicationActivated", "app_id": "com.apple.calculator",
             "app_name": "Calculator"},
            {"event": "AXWindowMoved", "app_id": "com.apple.textedit",
             "app_name": "TextEdit"},
            {"event": "AXApplicationActivated", "app_id": "com.apple.textedit",
             "app_name": "TextEdit"},
        ]
        with tempfile.TemporaryDirectory() as directory:
            store = WorkflowStore(Path(directory) / "skills.json")
            row = create_observed_skill_draft(
                store, rows, name="Open my writing apps", trigger="Start writing")
        self.assertEqual(row["skill_type"], "native_desktop")
        self.assertFalse(row["enabled"])
        self.assertEqual([step["parameters"]["app_name"] for step in row["actions"]],
                         ["Calculator", "TextEdit"])

    def test_no_confident_app_action_means_no_saved_draft(self):
        with tempfile.TemporaryDirectory() as directory:
            store = WorkflowStore(Path(directory) / "skills.json")
            with self.assertRaisesRegex(TeachModeError, "no application changes"):
                create_observed_skill_draft(
                    store, [{"event": "AXWindowMoved", "app_id": "com.apple.textedit",
                             "app_name": "TextEdit"}],
                    name="Open my writing apps", trigger="Start writing")
            self.assertEqual(store.list(), [])


if __name__ == "__main__":
    unittest.main()
