"""Typed desktop and Calculator regressions, without input or screenshot access."""
from __future__ import annotations

import sys
import threading
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from core import calculator_ax as calc, native_desktop as nd, screenview
from core.computer_use_openai import ScreenFrame, _point
from core.desktop_session import DesktopUnavailable, require_desktop


class CalculatorTests(unittest.TestCase):
    def setUp(self):
        self.product = calc.parse_product("Calculate 27 × 13")
        self.labels = ["All Clear", "2", "7", "Multiply", "1", "3", "Equals"]
        self.taps = []
        self.states = ["99", "0", "2", "27", "27 ×", "27 × 1", "27 × 13", "351"]

    def observe(self):
        controls = [screenview.Element(i, "button", s, "", 0, 0, 20, 20)
                    for i, s in enumerate(self.labels)]
        controls.append(screenview.Element(20, "text", "Edit field", self.states[len(self.taps)], 0, 0, 20, 20))
        if len(self.taps) == 7:
            controls.append(screenview.Element(21, "text", "Last Expression", "27 × 13", 0, 0, 20, 20))
        return screenview.View(pid=42, window_id=9, source="ax", degraded=False, elements=controls)

    def run_workflow(self):
        def press(el, **kw):
            self.assertTrue(kw["allow_background"])
            self.taps.append(el.label)
            return SimpleNamespace(ok=True)
        with patch("core.screenact.accessibility_click", side_effect=press), \
                patch("core.screenact._place", side_effect=AssertionError("physical pointer moved")):
            return calc.execute(self.product, pid=42, observe=self.observe,
                                check=lambda: None, pause=lambda _: None)

    def test_exact_sequence_and_independent_result(self):
        self.assertEqual(self.run_workflow(), "351")
        self.assertEqual(self.taps, self.labels)

    def test_unchanged_state_never_repeats_press(self):
        self.states[1] = self.states[0]
        with self.assertRaisesRegex(calc.CalculatorError, "no input was retried"):
            self.run_workflow()
        self.assertEqual(self.taps, ["All Clear"])

    def test_right_number_but_wrong_expression_is_not_verified(self):
        observe = self.observe
        def wrong_expression():
            view = observe()
            if len(self.taps) == 7:
                view.elements.pop()
            return view
        self.observe = wrong_expression
        with self.assertRaisesRegex(calc.CalculatorError, "did not verify"):
            self.run_workflow()
        self.assertEqual(self.taps, self.labels)

    def test_parser_never_extracts_actions_from_longer_tasks(self):
        self.assertIsNone(calc.parse_product("Calculate 27 × 13 and paste it"))

    def test_parser_accepts_explicit_open_calculator_task_and_infers_target(self):
        text = "Open Calculator and calculate 27 * 13"
        product = calc.parse_product(text)
        self.assertEqual((product.left, product.right, product.result), ("27", "13", "351"))
        inferred = calc.parse_calculator_task(text)
        self.assertEqual((inferred.left, inferred.right), ("27", "13"))
        self.assertIsNone(calc.parse_calculator_task("Calculate 27 * 13"))

    def test_parser_accepts_gemini_app_suffix_without_swallowing_compound_tasks(self):
        product = calc.parse_calculator_task("Calculate 27 * 13 in Calculator")
        self.assertEqual((product.left, product.right, product.result), ("27", "13", "351"))
        self.assertIsNone(calc.parse_calculator_task(
            "Calculate 27 * 13 in Calculator and paste it"))

    def test_parser_accepts_open_calculator_and_do_multiplication(self):
        product = calc.parse_calculator_task("Open Calculator and do 45*13")
        self.assertEqual((product.left, product.right, product.result), ("45", "13", "585"))


class DesktopTests(unittest.TestCase):
    def test_stale_frame_does_not_dispatch_and_clears_overlay(self):
        events = []
        before = nd.Screenshot((-200, 0, 100, 100), (200, 200), "a" * 64, b"")
        current = nd.Screenshot(before.bounds, before.size, "b" * 64, b"")
        with patch.object(nd.sys, "platform", "darwin"), patch.object(nd, "require_desktop"), \
                patch("core.desktop_session.hardware_activity", return_value=(0,) * 10), \
                patch.object(nd, "_capture", return_value=current), \
                patch.object(screenview, "is_own_pid", return_value=False), patch("core.screenact.click") as click:
            result = nd.submit(nd.VisualClickRequest(nd.WindowTarget(1, 2), before, (10, 10), "c" * 64),
                               pointer=events.append)
        self.assertEqual(result.status, nd.Status.STALE)
        self.assertEqual(result.dispatched, 0)
        self.assertEqual(events, [{"phase": "clear"}])
        click.assert_not_called()

    def test_cancelled_before_capture(self):
        stop = threading.Event()
        stop.set()
        events = []
        with patch.object(nd.sys, "platform", "darwin"), patch.object(nd, "_capture") as capture:
            result = nd.submit(nd.ObserveRequest(screenshot=True), cancel_event=stop, pointer=events.append)
        self.assertEqual(result.status, nd.Status.CANCELLED)
        self.assertEqual(events, [{"phase": "clear"}])
        capture.assert_not_called()

    def test_locked_console_is_refused(self):
        quartz = SimpleNamespace(CGSessionCopyCurrentDictionary=lambda: {
            "CGSSessionScreenIsLocked": True, "kCGSSessionOnConsoleKey": True,
            "kCGSessionLoginDoneKey": True})
        with patch.dict(sys.modules, Quartz=quartz):
            with self.assertRaisesRegex(DesktopUnavailable, "locked"):
                require_desktop()

    def test_human_input_stops_action_at_next_checkpoint(self):
        def action(_request, check, _sent, _pause):
            check()
            self.fail("action reached dispatch")
        with patch.object(nd.sys, "platform", "darwin"), patch.object(nd, "require_desktop"), \
                patch("core.desktop_session.hardware_activity", side_effect=[(0,), (1,)]), \
                patch.object(nd, "_app_action", side_effect=action):
            result = nd.submit(nd.AppRequest("open", "com.apple.calculator"))
        self.assertEqual(result.status, nd.Status.CANCELLED)
        self.assertEqual(result.dispatched, 0)

    def test_switch_activates_exact_running_bundle_and_verifies_pid(self):
        path = "/System/Applications/TextEdit.app"
        app = SimpleNamespace(processIdentifier=lambda: 12, isTerminated=lambda: False,
                              bundleURL=lambda: SimpleNamespace(path=lambda: path))
        appkit = SimpleNamespace(NSWorkspace=object(), NSRunningApplication=SimpleNamespace(
            runningApplicationsWithBundleIdentifier_=lambda _bid: [app]))
        with patch.dict(sys.modules, AppKit=appkit), patch.object(screenview, "is_own_pid", return_value=False), \
                patch.object(screenview, "foreground_pid", side_effect=[99, 12]), \
                patch.object(nd.subprocess, "run", return_value=SimpleNamespace(returncode=0)) as launch:
            sent = []
            detail = nd._app_action(nd.AppRequest("switch", "com.apple.TextEdit"),
                                    lambda: 2, sent.append, lambda _: None)
        launch.assert_called_once_with(["/usr/bin/open", "-a", path], capture_output=True, timeout=2, check=False)
        self.assertEqual(sent, ["switch"])
        self.assertIn("verified", detail)

    def test_only_the_registered_own_passive_window_is_excluded_from_hit_testing(self):
        import os
        pid = os.getpid()
        bounds = dict(X=0, Y=0, Width=80, Height=80)
        def row(owner, wid, layer):
            return dict(kCGWindowOwnerPID=owner, kCGWindowNumber=wid,
                        kCGWindowLayer=layer, kCGWindowBounds=bounds)
        rows = [row(pid, 10, 2), row(pid + 1, 10, 2), row(pid, 11, 0)]
        quartz = SimpleNamespace(kCGWindowListOptionOnScreenOnly=1,
                                kCGWindowListExcludeDesktopElements=2, kCGNullWindowID=0,
                                CGWindowListCopyWindowInfo=lambda *_: rows)
        with patch.dict(sys.modules, Quartz=quartz), patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "_passive_mac_window_ids", {10}):
            self.assertEqual(screenview.window_pid_at(20, 20), pid + 1)
            self.assertEqual(screenview.mac_window_id_at(20, 20), 11)

    def test_retina_edge_and_negative_origin(self):
        shot = nd.Screenshot((-300, -100, 300, 100), (600, 150), "", b"")
        self.assertEqual(shot.scales, (2, 1.5))
        self.assertEqual(shot.desktop_point((599, 149)), (-1, -1))
        with self.assertRaises(ValueError):
            shot.desktop_point((600, 149))
        frame = ScreenFrame("", *shot.size, nd._bounds(shot.bounds), 2)
        p = _point({"x": 599, "y": 149}, frame)
        self.assertEqual((p.x, p.y), (-1, -1))

    def test_visual_success_requires_fresh_expected_pixels(self):
        before = nd.Screenshot((10, 20, 100, 80), (200, 160), "a" * 64, b"")
        after = nd.Screenshot(before.bounds, before.size, "b" * 64, b"")
        def click(point, *, observer, before_press):
            self.assertEqual((point.x, point.y), (60, 60))
            before_press()
            return SimpleNamespace(ok=True)
        with patch.object(nd.sys, "platform", "darwin"), patch.object(nd, "require_desktop"), \
                patch("core.desktop_session.hardware_activity", return_value=(0,)), \
                patch.object(nd, "_capture", side_effect=[before, before, after]), \
                patch.object(screenview, "is_own_pid", return_value=False), \
                patch.object(screenview, "foreground_pid", return_value=1), \
                patch.object(screenview, "window_pid_at", return_value=1), \
                patch.object(screenview, "mac_window_id_at", return_value=2), \
                patch("core.screenact.click", side_effect=click) as native_click:
            result = nd.submit(nd.VisualClickRequest(nd.WindowTarget(1, 2), before, (100, 80), after.digest))
        self.assertEqual(result.status, nd.Status.VERIFIED)
        self.assertEqual(result.dispatched, 1)
        native_click.assert_called_once()

    def test_scroll_rechecks_then_verifies_same_geometry(self):
        before = nd.Screenshot((10, 20, 100, 80), (200, 160), "a" * 64, b"")
        moved = nd.Screenshot((11, 20, 100, 80), before.size, "b" * 64, b"")
        after = nd.Screenshot(before.bounds, before.size, moved.digest, b"")

        def scroll(direction, amount, *, target, observer, before_wheel):
            self.assertEqual((direction, amount, target.x, target.y), ("down", 2, 60, 60))
            before_wheel()
            return SimpleNamespace(ok=True)

        with patch.object(nd.sys, "platform", "darwin"), patch.object(nd, "require_desktop"), \
                patch("core.desktop_session.hardware_activity", return_value=(0,) * 10), \
                patch.object(nd, "_capture", side_effect=[before, before, moved, after]) as capture, \
                patch.object(screenview, "is_own_pid", return_value=False), \
                patch.object(screenview, "foreground_pid", return_value=1), \
                patch.object(screenview, "window_pid_at", return_value=1), \
                patch.object(screenview, "mac_window_id_at", return_value=2), \
                patch("core.screenact.scroll", side_effect=scroll) as native_scroll:
            result = nd.submit(nd.VisualScrollRequest(nd.WindowTarget(1, 2), before, (100, 80),
                                                     after.digest, "down", 2))
        self.assertEqual(result.status, nd.Status.VERIFIED)
        self.assertEqual(result.dispatched, 1)
        self.assertEqual(capture.call_count, 4)
        native_scroll.assert_called_once()

    def test_visual_input_interrupts_during_initial_capture(self):
        before = nd.Screenshot((10, 20, 100, 80), (200, 160), "a" * 64, b"")
        with patch.object(nd.sys, "platform", "darwin"), patch.object(nd, "require_desktop"), \
                patch("core.desktop_session.hardware_activity", side_effect=[(0,) * 10, (0,) * 9 + (1,)]), \
                patch.object(nd, "_capture", return_value=before), \
                patch.object(screenview, "is_own_pid", return_value=False), \
                patch("core.screenact.click") as native_click:
            result = nd.submit(nd.VisualClickRequest(nd.WindowTarget(1, 2), before, (100, 80), "b" * 64))
        self.assertEqual(result.status, nd.Status.CANCELLED)
        native_click.assert_not_called()


if __name__ == "__main__":
    unittest.main()
