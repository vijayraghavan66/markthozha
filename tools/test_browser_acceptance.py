"""Headless browser acceptance is isolated and reports honest limits."""
from __future__ import annotations

import json
import tempfile
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from urllib.error import HTTPError, URLError
from urllib.request import urlopen

from core import browser_acceptance as browser


class BrowserAcceptanceTests(unittest.TestCase):
    def test_origin_guard_rejects_external_hosts_and_ports(self):
        origin = "http://127.0.0.1:9001"
        self.assertTrue(browser._same_origin("http://127.0.0.1:9001/a", origin))
        self.assertFalse(browser._same_origin("http://127.0.0.1:9002/a", origin))
        self.assertFalse(browser._same_origin("https://example.com/a", origin))
        self.assertFalse(browser._same_origin("file:///etc/passwd", origin))

    def test_static_server_hides_dotfiles_and_directory_listings(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "index.html").write_text("<h1>ok</h1>", encoding="utf-8")
            (root / ".env").write_text("secret", encoding="utf-8")
            (root / "api_keys.json").write_text("secret", encoding="utf-8")
            (root / "assets").mkdir()
            server = ThreadingHTTPServer(("127.0.0.1", 0), browser._handler_for(root.resolve()))
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            base = f"http://127.0.0.1:{server.server_address[1]}"
            try:
                with urlopen(base + "/", timeout=1) as response:
                    self.assertIn(b"ok", response.read())
                for target in ("/.env", "/api_keys.json", "/assets/"):
                    with self.assertRaises(HTTPError) as error:
                        urlopen(base + target, timeout=1)
                    error.exception.close()
            finally:
                server.shutdown()
                server.server_close()
                thread.join(timeout=1)

    def test_playwright_absence_is_reported_as_unverified(self):
        if __import__("importlib").util.find_spec("playwright"):
            self.skipTest("Playwright is installed in this test environment")

        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "site"
            root.mkdir()
            (root / "index.html").write_text("<h1>Site</h1>", encoding="utf-8")
            result = browser.verify_static_site(root)
        self.assertEqual(result.status, "unavailable")
        self.assertFalse(result.passed)
        self.assertIn("unverified", result.summary)

    @unittest.skipUnless(__import__("importlib").util.find_spec("playwright"),
                         "Playwright is optional in the test environment")
    def test_real_browser_checks_navigation_interaction_forms_and_viewports(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "site"
            root.mkdir()
            (root / "index.html").write_text("""<!doctype html>
              <html><head><meta name=viewport content="width=device-width,initial-scale=1">
              <title>Disposable Site</title><style>body{font-family:sans-serif}</style></head>
              <body><main><h1>Disposable portfolio</h1><a href="/about.html">About</a>
              <a href="https://example.invalid">External</a>
              <button id="toggle" aria-label="Show details">Show details</button>
              <p id="details" hidden>More</p>
              <form><label>Email <input type=email required></label><button type=submit>Continue</button>
              <output></output></form>
              <img src="/pixel.svg" alt="">
              <script>
                document.querySelector('#toggle').onclick=()=>document.querySelector('#details').hidden=false;
                document.querySelector('form').onsubmit=e=>{e.preventDefault();document.querySelector('output').textContent='Received'};
                fetch('https://example.invalid/collect').catch(()=>{});
              </script></main></body></html>""", encoding="utf-8")
            (root / "about.html").write_text("<title>About</title><h1>About</h1>", encoding="utf-8")
            (root / "pixel.svg").write_text(
                '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"></svg>', encoding="utf-8")
            evidence = Path(temp) / "evidence"
            result = browser.verify_static_site(root, artifact_root=evidence)
            self.assertTrue(result.passed, result.checks)
            self.assertTrue(result.checks["page_load"])
            self.assertEqual(result.checks["title"], "Disposable Site")
            self.assertTrue(any(row.get("status") == 200 for row in result.checks["internal_links"]))
            self.assertTrue(any(row.get("status") == "changed" for row in result.checks["buttons"]))
            self.assertIn("submit_event_observed", [row.get("status") for row in result.checks["forms"]])
            self.assertGreater(result.checks["blocked_external_requests"], 0)
            self.assertLessEqual(result.checks["responsive"]["mobile"]["scrollWidth"], 361)
            self.assertEqual(len(result.screenshots), 2)
            for path in result.screenshots:
                self.assertTrue(Path(path).is_file())
            report = json.loads(Path(result.report_path).read_text(encoding="utf-8"))
            self.assertEqual(report["status"], "passed")
            self.assertTrue(report["limitations"])

    @unittest.skipUnless(__import__("importlib").util.find_spec("playwright"),
                         "Playwright is optional in the test environment")
    def test_runtime_errors_broken_links_and_mobile_overflow_fail(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "site"
            root.mkdir()
            (root / "index.html").write_text("""<!doctype html>
              <meta name=viewport content="width=device-width,initial-scale=1">
              <title>Broken fixture</title><h1>Broken</h1><a href="/missing.html">Missing</a>
              <div style="width:1000px">Too wide</div><script>throw new Error('fixture failure')</script>""",
                                            encoding="utf-8")
            result = browser.verify_static_site(root, artifact_root=Path(temp) / "evidence")
            self.assertFalse(result.passed)
            self.assertTrue(result.checks["runtime_errors"])
            self.assertTrue(result.checks["internal_links"])
            self.assertGreater(result.checks["responsive"]["mobile"]["scrollWidth"], 360)

    @unittest.skipUnless(__import__("importlib").util.find_spec("playwright"),
                         "Playwright is optional in the test environment")
    def test_file_scheme_navigation_cannot_replace_preview_with_host_content(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "site"
            root.mkdir()
            (root / "index.html").write_text("""<!doctype html><title>Safe</title>
              <h1>Safe</h1><button id=escape>Open local file</button>
              <script>document.querySelector('#escape').onclick=()=>location.href='file:///etc/passwd';</script>""",
                                            encoding="utf-8")
            result = browser.verify_static_site(root, artifact_root=Path(temp) / "evidence")
            self.assertTrue(result.passed, result.checks)
            self.assertTrue(result.checks["page_load"])
            self.assertEqual(result.checks["title"], "Safe")
            report = Path(result.report_path).read_text(encoding="utf-8")
            self.assertNotIn("root:", report)


if __name__ == "__main__":
    unittest.main()
