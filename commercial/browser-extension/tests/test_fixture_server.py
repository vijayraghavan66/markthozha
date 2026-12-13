import json
import sys
import threading
import unittest
from urllib.error import HTTPError
from pathlib import Path
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from fixture_server import make_server


class FixtureServerTests(unittest.TestCase):
    def setUp(self):
        self.server = make_server(0)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)

    def get_json(self, path="/api/state"):
        with urlopen(self.base + path, timeout=2) as response:
            self.assertEqual(response.status, 200)
            return json.loads(response.read())

    def post_json(self, path, payload=None):
        body = json.dumps(payload or {}).encode()
        request = Request(self.base + path, data=body, headers={"Content-Type": "application/json"})
        with urlopen(request, timeout=2) as response:
            self.assertEqual(response.status, 200)
            return json.loads(response.read())

    def test_page_is_local_and_starts_ready(self):
        with urlopen(self.base + "/", timeout=2) as response:
            html = response.read().decode()
            self.assertIn("Thozha Disposable Browser Fixture", html)
            self.assertIn("Toggle fixture", html)
            self.assertIn("autocomplete=\"one-time-code\"", html)
            self.assertIn("data-fixture-state>State: ready</p>", html)
        self.assertEqual(self.get_json(), {"state": "State: ready", "note": "", "revision": 0})

    def test_new_page_renders_authoritative_current_state(self):
        self.assertEqual(self.post_json("/api/toggle")["state"], "State: advanced")
        with urlopen(self.base + "/", timeout=2) as response:
            self.assertIn("data-fixture-state>State: advanced</p>", response.read().decode())

    def test_actions_are_independently_verifiable_over_loopback_api(self):
        self.assertEqual(self.post_json("/api/toggle")["state"], "State: advanced")
        self.assertEqual(self.get_json()["revision"], 1)
        saved = self.post_json("/api/note", {"note": "Acceptance note"})
        self.assertEqual(saved["state"], "State: Acceptance note")
        self.assertEqual(self.get_json(), {"state": "State: Acceptance note", "note": "Acceptance note", "revision": 2})

    def test_fixture_rejects_unknown_routes_and_oversized_notes(self):
        request = Request(self.base + "/api/note", data=json.dumps({"note": "x" * 121}).encode(),
                          headers={"Content-Type": "application/json"})
        with self.assertRaises(HTTPError) as oversized:
            urlopen(request, timeout=2)
        self.assertEqual(oversized.exception.code, 400)
        oversized.exception.close()
        with self.assertRaises(HTTPError) as unknown:
            urlopen(self.base + "/private", timeout=2)
        self.assertEqual(unknown.exception.code, 404)
        unknown.exception.close()
        self.assertEqual(self.get_json()["revision"], 0)


if __name__ == "__main__":
    unittest.main()
