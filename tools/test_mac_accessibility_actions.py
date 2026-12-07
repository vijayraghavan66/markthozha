"""Native macOS accessibility activation is exact and pointer-free."""
from __future__ import annotations

import sys
import unittest
from types import SimpleNamespace
from unittest.mock import ANY, patch

from core import screenview
from core.screenview import Element


class MacAccessibilityActionTests(unittest.TestCase):
    def setUp(self):
        self.target = Element(0, "button", "2", "", 364, 640, 48, 48)
        self.node = object()
        self.ax = SimpleNamespace(
            AXIsProcessTrusted=lambda: True,
            AXUIElementCreateApplication=lambda _pid: object(),
            AXUIElementCopyActionNames=lambda _node, _out: (0, ["AXPress"]),
            AXUIElementPerformAction=lambda _node, _action: 0,
        )

    def test_foreground_pid_uses_the_macos_platform_dispatcher(self):
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "_foreground", return_value=("Calculator", "", 123, 123)):
            self.assertEqual(screenview.foreground_pid(), 123)

    def test_foreground_pid_routes_windows_to_its_named_implementation(self):
        with patch.object(screenview, "_OS", "windows"), \
                patch.object(screenview, "_windows_foreground_pid", return_value=456):
            self.assertEqual(screenview.foreground_pid(), 456)

    def test_success_revalidates_exact_foreground_target_then_presses_ax(self):
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "foreground_pid", return_value=123), \
                patch.dict(sys.modules, {"ApplicationServices": self.ax}), \
                patch.object(screenview, "_ax_children", return_value=[]), \
                patch.object(screenview, "_element_from_ax", return_value=(self.target, "")), \
                patch.object(self.ax, "AXUIElementPerformAction", return_value=0) as perform:
            ok, detail = screenview.perform_mac_accessibility_action(123, self.target)
        self.assertTrue(ok)
        self.assertIn("without moving the system pointer", detail)
        perform.assert_called_once_with(ANY, "AXPress")

    def test_wrong_foreground_fails_before_accessibility_dispatch(self):
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "foreground_pid", return_value=456), \
                patch.dict(sys.modules, {"ApplicationServices": self.ax}), \
                patch.object(self.ax, "AXUIElementPerformAction") as perform:
            ok, detail = screenview.perform_mac_accessibility_action(123, self.target)
        self.assertFalse(ok)
        self.assertIn("no longer in the foreground", detail)
        perform.assert_not_called()

    def test_stale_or_ambiguous_element_fails_without_ax_press(self):
        wrong = Element(0, "button", "3", "", 364, 640, 48, 48)
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "foreground_pid", return_value=123), \
                patch.dict(sys.modules, {"ApplicationServices": self.ax}), \
                patch.object(screenview, "_ax_children", return_value=[]), \
                patch.object(screenview, "_element_from_ax", return_value=(wrong, "")), \
                patch.object(self.ax, "AXUIElementPerformAction") as perform:
            ok, detail = screenview.perform_mac_accessibility_action(123, self.target)
        self.assertFalse(ok)
        self.assertIn("changed or is ambiguous", detail)
        perform.assert_not_called()

    def test_editor_without_axenabled_requires_focused_writable_selection(self):
        attrs = {"AXRole": "AXTextArea", "AXFocused": True, "AXPosition": "pos", "AXSize": "size"}
        native = SimpleNamespace(
            kAXValueCGPointType=1, kAXValueCGSizeType=2,
            AXValueGetValue=lambda _v, kind, _out: (True, SimpleNamespace(x=10, y=20)
                         if kind == 1 else SimpleNamespace(width=200, height=100)),
            AXUIElementIsAttributeSettable=lambda *_: (0, True),
        )
        cases = [({}, (0, True), True), ({"AXEnabled": False}, (0, True), False),
                 ({}, (0, False), False), ({}, (-1, True), False),
                 ({"AXFocused": False}, (0, True), False),
                 ({"AXSubrole": "AXSecureTextField"}, (0, True), False)]
        for overrides, settable, expected in cases:
            with self.subTest(overrides=overrides, settable=settable), \
                    patch.object(screenview, "_ax_attr", side_effect=lambda _a, _n, name: (attrs | overrides).get(name)), \
                    patch.object(native, "AXUIElementIsAttributeSettable", return_value=settable):
                element, _ = screenview._element_from_ax(native, self.node, 0, 0)
                self.assertEqual(element.interactable, expected)

    def test_focused_text_inserts_only_through_selected_text_attribute(self):
        text_control = Element(0, "edit", "Document text", "existing", 10, 20, 200, 100,
                              focused=True)
        attrs = {"AXRole": "AXTextArea", "AXSubrole": "", "AXFocused": True}
        ax = SimpleNamespace(
            AXIsProcessTrusted=lambda: True,
            AXUIElementCreateSystemWide=lambda: object(),
            AXUIElementCopyAttributeValue=lambda _node, name, _out: (0, object()),
            AXUIElementSetAttributeValue=lambda _node, name, value: 0,
        )
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "foreground_pid", return_value=123), \
                patch.dict(sys.modules, {"ApplicationServices": ax}), \
                patch.object(screenview, "_ax_attr", side_effect=lambda _as, _node, name: attrs.get(name)), \
                patch.object(screenview, "_element_from_ax", return_value=(text_control, "")), \
                patch.object(ax, "AXUIElementCopyAttributeValue", return_value=(0, "")), \
                patch.object(ax, "AXUIElementSetAttributeValue", return_value=0) as set_attr:
            ok, detail, element = screenview.set_mac_focused_selected_text(123, "hello")
        self.assertTrue(ok)
        self.assertIn("selected text replaced", detail)
        self.assertIs(element, text_control)
        set_attr.assert_called_once_with(ANY, "AXSelectedText", "hello")

    def test_secure_or_unfocused_text_control_is_never_set(self):
        ax = SimpleNamespace(
            AXIsProcessTrusted=lambda: True,
            AXUIElementCreateSystemWide=lambda: object(),
            AXUIElementCopyAttributeValue=lambda *_a: (0, object()),
            AXUIElementSetAttributeValue=lambda *_a: 0,
        )
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "foreground_pid", return_value=123), \
                patch.dict(sys.modules, {"ApplicationServices": ax}), \
                patch.object(screenview, "_ax_attr", side_effect=lambda _as, _node, name: {
                    "AXRole": "AXTextField", "AXSubrole": "AXSecureTextField", "AXFocused": True,
                }.get(name)), \
                patch.object(ax, "AXUIElementSetAttributeValue") as set_attr:
            ok, detail, element = screenview.set_mac_focused_selected_text(123, "do not insert")
        self.assertFalse(ok)
        self.assertIn("secure field", detail)
        self.assertIsNone(element)
        set_attr.assert_not_called()


if __name__ == "__main__":
    unittest.main()
