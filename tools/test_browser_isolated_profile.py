"""Visible browser navigation can use a profile isolated from user tabs."""
from __future__ import annotations

import asyncio
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from actions import browser_control as browser


class FakePage:
    def __init__(self, url="about:blank", title=""):
        self.url = url
        self._title = title
        self.brought_forward = False

    def is_closed(self):
        return False

    async def goto(self, url, **_kwargs):
        self.url = url

    async def title(self):
        return self._title

    async def bring_to_front(self):
        self.brought_forward = True


class IsolatedBrowserTests(unittest.IsolatedAsyncioTestCase):
    async def test_isolated_chromium_uses_only_thozha_profile_and_is_visible(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            page = FakePage(title="Public research")
            context = SimpleNamespace(pages=[page])
            launch = AsyncMock(return_value=context)
            session = browser._BrowserSession("chrome", isolated_profile=True)
            session._pw = SimpleNamespace(chromium=SimpleNamespace(
                launch_persistent_context=launch))
            with patch("actions.browser_control.Path.home", return_value=home), \
                    patch("actions.browser_control._resolve_browser", return_value={
                        "engine": "chromium", "exe": None, "channel": None}), \
                    patch("actions.browser_control.appidentity.running",
                          side_effect=AssertionError("isolated mode must not inspect user browser state")):
                await session._launch()
                result = await session.go_to("https://example.org/research")

            called_profile = Path(launch.call_args.args[0])
            self.assertEqual(called_profile, home / ".jarvis_profiles" / "isolated" / "chrome")
            self.assertTrue(launch.call_args.kwargs["headless"] is False)
            if browser._OS == "mac":
                self.assertIn("--no-sandbox",
                              launch.call_args.kwargs["ignore_default_args"])
            self.assertTrue(session.isolated_profile)
            self.assertEqual(session.profile_kind, "isolated")
            self.assertTrue(page.brought_forward)
            self.assertIn("https://example.org/research", result)
            self.assertIn("Public research", result)
            self.assertIn("profile=isolated", result)

    def test_registry_keeps_isolated_session_separate_and_reuses_it(self):
        registry = browser._SessionRegistry()

        class StubSession:
            def __init__(self, name, isolated_profile=False):
                self.browser_name = name
                self.isolated_profile = isolated_profile
                self.profile_kind = "isolated" if isolated_profile else "real"
                self.started = False

            def start(self):
                self.started = True

        with patch("actions.browser_control._BrowserSession", StubSession):
            isolated = registry.get("chrome", isolated_profile=True)
            continuation = registry.get("chrome")
            ordinary = registry._get_or_create("chrome", isolated_profile=False)
            self.assertIs(continuation, isolated)
            self.assertIsNot(ordinary, isolated)
            self.assertEqual(set(registry._sessions), {"chrome::isolated", "chrome"})
            self.assertTrue(registry.has("chrome"))
            self.assertTrue(registry.has("chrome", isolated_profile=True))

    def test_isolated_navigation_does_not_call_native_user_browser(self):
        class StubSession:
            async def go_to(self, _url):
                return "status=done action=browser_control opened=https://example.org/ profile=isolated verified=True"

            def run(self, coro, timeout=60):
                return asyncio.run(coro)

        class StubRegistry:
            def __init__(self):
                self.session = StubSession()
                self.created_with_isolated = None

            def has(self, _browser=None, **_kwargs):
                return False

            def get(self, _browser=None, *, isolated_profile=False):
                self.created_with_isolated = isolated_profile
                return self.session

        registry = StubRegistry()
        with patch.object(browser, "_registry", registry), \
                patch.object(browser, "_open_native",
                              side_effect=AssertionError("must not open the real browser profile")):
            result = browser.browser_control({
                "action": "go_to", "browser": "chrome",
                "url": "https://example.org/", "isolated_profile": True,
            })
        self.assertTrue(registry.created_with_isolated)
        self.assertIn("verified=True", result)
        self.assertIn("profile=isolated", result)

    def test_default_actions_drive_the_users_real_signed_in_browser(self):
        from core import real_browser
        with patch.object(real_browser, "supported", return_value=True), \
                patch.object(real_browser, "navigate",
                             return_value="status=done profile=real") as nav, \
                patch.object(real_browser, "click",
                             return_value="status=done clicked=Sign in") as click, \
                patch.object(browser, "_open_native",
                             side_effect=AssertionError("no blind launch")), \
                patch.object(browser._registry, "get",
                             side_effect=AssertionError("no sandbox profile")), \
                patch.object(browser._registry, "has", return_value=False):
            r1 = browser.browser_control({"action": "go_to", "browser": "chrome",
                                          "url": "example.org"})
            r2 = browser.browser_control({"action": "smart_click", "browser": "chrome",
                                          "description": "Sign in"})
        nav.assert_called_once_with("https://example.org", "chrome", new_tab=False)
        click.assert_called_once_with("Sign in", "chrome")
        self.assertIn("profile=real", r1)
        self.assertIn("status=done", r2)

    def test_default_navigation_falls_back_to_native_where_unsupported(self):
        from core import real_browser
        with patch.object(real_browser, "supported", return_value=False), \
                patch.object(browser, "_open_native", return_value="status=unverified action=browser_control") as native, \
                patch.object(browser._registry, "has", return_value=False):
            result = browser.browser_control({
                "action": "go_to", "browser": "chrome", "url": "https://example.org/"})
        native.assert_called_once()
        self.assertIn("status=unverified", result)


if __name__ == "__main__":
    unittest.main()
