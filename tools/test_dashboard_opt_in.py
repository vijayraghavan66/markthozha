"""Remote dashboard construction is deferred until the owner asks for it."""
from __future__ import annotations

import asyncio
import unittest
from unittest.mock import patch

import main


class FakeDashboard:
    instances = 0

    def __init__(self):
        type(self).instances += 1
        self._bind_error = ""
        self._phone_audio_queue = asyncio.Queue()

    def set_connect_callback(self, _fn):
        pass

    async def serve(self):
        await asyncio.sleep(0)

    def wait_ready(self, _timeout):
        return True


class Host:
    _dashboard = None
    _tasks = None

    def __init__(self):
        self._tasks = []
        self.ui = type("UI", (), {"write_log": lambda *_: None})()

    def _keep_task(self, task):
        self._tasks.append(task)

    def _on_phone_connected(self):
        pass

    async def _process_dashboard_commands(self):
        await asyncio.sleep(3600)


class DashboardOptInTests(unittest.TestCase):
    def test_dashboard_is_created_only_by_explicit_start_and_forces_tls(self):
        FakeDashboard.instances = 0
        host = Host()

        async def run():
            with patch("memory.config_manager.update_config") as update, \
                    patch("dashboard.server.DashboardServer", FakeDashboard):
                self.assertEqual(FakeDashboard.instances, 0)
                self.assertTrue(await main.ThozhaLive._start_dashboard(host))
                update.assert_called_once_with(dashboard_https=True)
                self.assertEqual(FakeDashboard.instances, 1)
            for task in host._tasks:
                task.cancel()
            await asyncio.gather(*host._tasks, return_exceptions=True)

        asyncio.run(run())


if __name__ == "__main__":
    unittest.main()
