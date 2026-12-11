"""Unexpected model shutdown calls must not close the live app silently."""
from __future__ import annotations

import asyncio
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import main


class ShutdownConfirmationTests(unittest.TestCase):
    def test_shutdown_tool_waits_for_owner_confirmation_before_closing(self):
        live = main.JarvisLive.__new__(main.JarvisLive)
        live.ui = SimpleNamespace(muted=True, set_state=Mock(), write_log=Mock())
        live.session = None
        live._action_registry = SimpleNamespace(scheduling=lambda _name: None)
        live._plugin_registry = SimpleNamespace(scheduling=lambda _name: None)
        live._live_nonblocking_tools = set()
        pending = {}

        def request(**kwargs):
            pending.update(kwargs)
            return "[CONFIRMATION_PENDING]"

        async def invoke():
            return await live._execute_tool(SimpleNamespace(
                id="shutdown-call", name="shutdown_jarvis", args={}))

        with patch.object(main.confirm_gate, "request", side_effect=request), \
             patch("main._exit_process") as exit_process:
            response = asyncio.run(invoke())

        self.assertEqual(response.response["result"], "[CONFIRMATION_PENDING]")
        self.assertEqual(pending["title"], "Close Thozha")
        self.assertIn("closes the Thozha 3.0 app", pending["detail"])
        exit_process.assert_not_called()


if __name__ == "__main__":
    unittest.main()
