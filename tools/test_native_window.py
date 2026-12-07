"""Exact-window focus regression using fake Quartz and Accessibility objects."""
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from core import native_desktop as nd, native_window, screenview


class WindowRaiseTests(unittest.TestCase):
    def setUp(self):
        self.focused = 'other'
        self.foreground = 42
        self.nodes = ['selected', 'other']
        self.performed = Mock(side_effect=self.perform)
        self.ax = SimpleNamespace(
            AXIsProcessTrusted=lambda: True,
            AXUIElementCreateApplication=lambda pid: 'app',
            AXUIElementSetMessagingTimeout=lambda app, seconds: None,
            AXValueGetValue=lambda value, kind, _: (True, value),
            kAXValueCGPointType=1,
            kAXValueCGSizeType=2,
            AXUIElementPerformAction=self.performed,
        )
        self.quartz = SimpleNamespace(kCGWindowListOptionIncludingWindow=1,
            CGWindowListCopyWindowInfo=lambda *_: [dict(kCGWindowNumber=9, kCGWindowOwnerPID=42,
                kCGWindowLayer=0, kCGWindowBounds=dict(X=4, Y=8, Width=120, Height=80))])

    def perform(self, node, action):
        self.focused = node
        return 0

    def attribute(self, _ax, node, name):
        return {'AXWindows': self.nodes, 'AXFocusedWindow': self.focused,
                'AXPosition': SimpleNamespace(x=4, y=8),
                'AXSize': SimpleNamespace(width=120 if node == 'selected' else 90, height=80)}.get(name)

    def execute(self, sent):
        with patch.dict(sys.modules, ApplicationServices=self.ax, Quartz=self.quartz), \
                patch.object(screenview, 'foreground_pid', side_effect=lambda: self.foreground), \
                patch.object(screenview, 'is_own_pid', return_value=False), \
                patch.object(screenview, '_ax_attr', side_effect=self.attribute):
            return native_window.execute(nd.WindowRequest(nd.WindowTarget(42, 9), 'raise'),
                                         lambda: 1, sent, lambda _: None, nd._verify)

    def test_raises_exact_window_and_reads_back_focus(self):
        sent = Mock()
        self.assertIn('verified', self.execute(sent))
        self.performed.assert_called_once_with('selected', 'AXRaise')
        sent.assert_called_once_with('raise')
        self.assertIn('already', self.execute(sent))
        self.performed.assert_called_once()

    def test_does_not_activate_another_app_implicitly(self):
        self.foreground = 43
        with self.assertRaisesRegex(ValueError, 'Switch to the selected application'):
            self.execute(Mock())
        self.performed.assert_not_called()

    def test_acknowledgement_without_focus_is_not_success_or_retried(self):
        self.performed.side_effect = None
        self.performed.return_value = 0
        sent = Mock()
        with self.assertRaisesRegex(nd._Stop, 'could not be verified'):
            self.execute(sent)
        self.performed.assert_called_once()
        sent.assert_called_once_with('raise')
