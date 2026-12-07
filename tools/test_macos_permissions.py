"""Read-only macOS TCC preflight and permission failure coverage."""
from __future__ import annotations

import sys
import types
import unittest
from unittest.mock import patch

from core import platform_support, screenact, screenview


def _preflight_modules(*, accessibility=None, screen_recording=None,
                       microphone_status=None, include_ax=True,
                       include_quartz=True, include_av=True):
    """Install tiny fake PyObjC modules; no native permission APIs are called."""
    modules = {}
    if include_ax:
        ax = types.ModuleType("ApplicationServices")
        if accessibility is not None:
            ax.AXIsProcessTrusted = lambda: accessibility
        modules["ApplicationServices"] = ax
    else:
        modules["ApplicationServices"] = types.ModuleType("ApplicationServices")
    if include_quartz:
        quartz = types.ModuleType("Quartz")
        if screen_recording is not None:
            quartz.CGPreflightScreenCaptureAccess = lambda: screen_recording
        modules["Quartz"] = quartz
    else:
        modules["Quartz"] = types.ModuleType("Quartz")
    av = types.ModuleType("AVFoundation")
    av.AVMediaTypeAudio = "soun"
    av.AVAuthorizationStatusAuthorized = 3
    av.AVAuthorizationStatusDenied = 2
    av.AVAuthorizationStatusRestricted = 1
    if include_av and microphone_status is not None:
        class AVCaptureDevice:
            @staticmethod
            def authorizationStatusForMediaType_(_media):
                return microphone_status
        av.AVCaptureDevice = AVCaptureDevice
    modules["AVFoundation"] = av
    return modules


class MacPermissionTests(unittest.TestCase):
    def test_macos_preflight_reports_both_permissions_granted(self):
        with patch.object(platform_support.platform, "system", return_value="Darwin"), \
                patch.dict(sys.modules, _preflight_modules(accessibility=True, screen_recording=True,
                                                           microphone_status=3)):
            self.assertEqual(platform_support.macos_permissions(), {
                "accessibility": True,
                "screen_recording": True,
                "microphone": True,
            })
            support = platform_support.detect()
        self.assertTrue(support.can_control_input)
        self.assertTrue(support.can_capture_screen)
        self.assertTrue(support.can_capture_microphone)

    def test_macos_preflight_denials_disable_only_the_relevant_capability(self):
        with patch.object(platform_support.platform, "system", return_value="Darwin"), \
                patch.dict(sys.modules, _preflight_modules(accessibility=False, screen_recording=True)):
            support = platform_support.detect()
        self.assertFalse(support.can_control_input)
        self.assertTrue(support.can_capture_screen)
        self.assertTrue(any("Accessibility permission is denied" in note for note in support.notes))

        with patch.object(platform_support.platform, "system", return_value="Darwin"), \
                patch.dict(sys.modules, _preflight_modules(accessibility=True, screen_recording=False,
                                                           microphone_status=2)):
            support = platform_support.detect()
        self.assertTrue(support.can_control_input)
        self.assertFalse(support.can_capture_screen)
        self.assertFalse(support.can_capture_microphone)
        self.assertTrue(any("Screen Recording permission is denied" in note for note in support.notes))
        self.assertTrue(any("Microphone permission is denied" in note for note in support.notes))

    def test_missing_preflight_apis_are_unknown_and_do_not_block_actions(self):
        with patch.object(platform_support.platform, "system", return_value="Darwin"), \
                patch.dict(sys.modules, _preflight_modules(include_ax=False, include_quartz=False,
                                                           include_av=False)):
            self.assertEqual(platform_support.macos_permissions(), {
                "accessibility": None,
                "screen_recording": None,
                "microphone": None,
            })
            support = platform_support.detect()
        self.assertTrue(support.can_control_input)
        self.assertTrue(support.can_capture_screen)
        self.assertTrue(support.can_capture_microphone)
        self.assertEqual(len(support.notes), 3)

    def test_capture_fails_clearly_when_screen_recording_is_denied(self):
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(platform_support, "macos_permissions", return_value={
                    "accessibility": True, "screen_recording": False
                }):
            with self.assertRaisesRegex(PermissionError, "Screen Recording permission is denied"):
                screenview.capture({"left": 0, "top": 0, "width": 1, "height": 1})

    def test_capture_keeps_existing_behavior_when_preflight_is_unknown(self):
        class FakeMSS:
            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def grab(self, _bounds):
                return types.SimpleNamespace(size=(1, 1), rgb=b"\xff\x00\x00")

        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "_mss", FakeMSS), \
                patch.object(platform_support, "macos_permissions", return_value={
                    "accessibility": None, "screen_recording": None
                }):
            image, monitor, scale = screenview.capture({"left": 0, "top": 0, "width": 1, "height": 1})
        self.assertEqual(image.size, (1, 1))
        self.assertEqual(monitor["width"], 1)
        self.assertEqual(scale, 1.0)

    def test_native_actuation_fails_clearly_when_accessibility_is_denied(self):
        denied = platform_support.Support(
            os_name="macOS", can_control_input=False,
            notes=["macOS Accessibility permission is denied for this app."],
        )
        with patch.object(screenact, "_HAS_PYAUTOGUI", True), \
                patch.object(screenact, "_support", denied):
            ok, message = screenact.available()
        self.assertFalse(ok)
        self.assertIn("Accessibility permission is denied", message)

if __name__ == "__main__":
    unittest.main()
