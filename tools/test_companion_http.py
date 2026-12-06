"""Loopback contract tests for the opt-in Android companion transport."""
from __future__ import annotations

import base64
import json
import socket
import tempfile
import unittest
from pathlib import Path
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from core.companion.http_server import start_companion_http_server
from core.companion.pairing import PairingAuthority
from core.tasks.companion import CompanionTaskAdapter
from core.tasks.engine import TaskEngine
from core.companion.development import CompanionDevelopmentAdapter
from core.codex_workspace import WorkspaceResult


class _SecretStore:
    def available(self):
        return True

    def is_protected(self, value):
        return str(value).startswith("test-protected:")

    def protect(self, value, name):
        payload = base64.b64encode((name + "\0" + value).encode()).decode()
        return "test-protected:" + payload

    def reveal(self, value, name):
        if not self.is_protected(value):
            return ""
        decoded = base64.b64decode(value.split(":", 1)[1]).decode()
        key, _, clear = decoded.partition("\0")
        return clear if key == name else ""


def _request(base, method, path, body=None, token=None):
    headers = {}
    payload = None
    if body is not None:
        payload = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = "Bearer " + token
    request = Request(base + path, data=payload, headers=headers, method=method)
    try:
        with urlopen(request, timeout=3) as response:
            return response.status, json.loads(response.read().decode("utf-8"))
    except HTTPError as exc:
        return exc.code, json.loads(exc.read().decode("utf-8"))


class CompanionHttpTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        agents = Path(__file__).resolve().parent.parent / "agents"
        self.engine = TaskEngine(
            root / "tasks", root / "reports", [agents], autostart=False,
            context_fn=lambda: {"assistant_name": "Mark", "user_name": "", "language": ""},
            ask_fn=lambda *_: {"text": "No model call is expected in this HTTP test."},
        )
        self.authority = PairingAuthority(root / "companion", secret_store=_SecretStore())
        self.tasks = CompanionTaskAdapter(self.engine, root / "companion" / "requests.sqlite3")
        projects_root = root / "JarvisProjects"
        self.dev_build_calls = []

        def build_project(project_dir, objective, **kwargs):
            self.dev_build_calls.append((project_dir, objective, kwargs))
            project_dir.joinpath("index.html").write_text("<h1>Built</h1>", encoding="utf-8")
            kwargs["progress"]("Codex completed a workspace step.")
            return WorkspaceResult(("index.html",), 0.01)

        self.development = CompanionDevelopmentAdapter(
            root / "companion" / "development.sqlite3", projects_root,
            builder=build_project, model_selector=lambda: "gpt-6-luna",
            is_still_authorized=lambda device: self.authority.has_scope(device, "development"),
        )
        self.server = start_companion_http_server(
            self.authority, self.tasks, enabled=True, host="127.0.0.1", port=0,
            request_timeout=0.25, development_adapter=self.development)
        host, port = self.server.address
        self.base = f"http://{host}:{port}"

    def tearDown(self):
        self.server.close()
        self.development.shutdown(wait=1.0)
        self.tmp.cleanup()

    def _pair(self):
        invitation = self.authority.create_invitation(self.base)
        phone_key = ec.generate_private_key(ec.SECP256R1())
        phone_public = phone_key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        phone_b64 = base64.b64encode(phone_public).decode("ascii")

        def sign(challenge):
            proof = phone_key.sign(challenge.encode("utf-8"), ec.ECDSA(hashes.SHA256()))
            return base64.b64encode(proof).decode("ascii")

        code, pending = _request(self.base, "POST", "/v1/jarvis/pair/complete", {
            "invitation_id": invitation["invitation_id"],
            "device_name": "Android test device",
            "public_key": phone_b64,
            "signature": sign(invitation["challenge"]),
        })
        self.assertEqual(code, 202)
        self.assertEqual(pending["status"], "PENDING_CONFIRMATION")
        status, state = _request(
            self.base, "GET", "/v1/jarvis/pair/status/" + invitation["invitation_id"])
        self.assertEqual(status, 200)
        self.assertEqual(state["status"], "PENDING_CONFIRMATION")
        approved = self.authority.approve(invitation["invitation_id"], approved=True)
        code, claim = _request(self.base, "POST", "/v1/jarvis/pair/claim", {
            "invitation_id": invitation["invitation_id"],
            "signature": sign(approved["claim_challenge"]),
        })
        self.assertEqual(code, 200)
        return pending["device_id"], claim["access_token"]

    def test_default_is_disabled_and_binding_is_loopback_only(self):
        self.assertIsNone(start_companion_http_server(self.authority, self.tasks))
        with self.assertRaises(ValueError):
            start_companion_http_server(
                self.authority, self.tasks, enabled=True, host="0.0.0.0", port=0)
        self.assertEqual(self.server.address[0], "127.0.0.1")

    def test_pair_task_status_cancel_and_auth_follow_mobile_contract(self):
        code, _ = _request(self.base, "GET", "/v1/jarvis/system/info")
        self.assertEqual(code, 401)
        device_id, token = self._pair()

        code, info = _request(self.base, "GET", "/v1/jarvis/system/info", token=token)
        self.assertEqual(code, 200)
        self.assertTrue(info["online"])
        self.assertGreaterEqual(info["uptime_seconds"], 0)

        key = "android-request-000001"
        body = {
            "objective": "Prepare a concise checklist",
            "capability_scope": ["assistant"],
            "idempotency_key": key,
            "requester_device_id": device_id,
        }
        code, submitted = _request(self.base, "POST", "/v1/jarvis/link/tasks?mode=async", body, token)
        self.assertEqual(code, 202)
        self.assertRegex(submitted["task_id"], r"^[0-9a-f]{32}$")
        self.assertEqual(submitted["state"], "queued")
        self.assertFalse(submitted["idempotent_replay"])
        code, replay = _request(self.base, "POST", "/v1/jarvis/link/tasks?mode=async", body, token)
        self.assertEqual(code, 202)
        self.assertTrue(replay["idempotent_replay"])
        self.assertEqual(submitted["task_id"], replay["task_id"])

        code, detail = _request(self.base, "GET", "/v1/jarvis/tasks/" + submitted["task_id"], token=token)
        self.assertEqual(code, 200)
        self.assertNotIn("report", detail["task"])
        self.assertNotIn(str(self.tmp.name), json.dumps(detail))
        code, status = _request(self.base, "GET", "/v1/jarvis/link/tasks/" + key, token=token)
        self.assertEqual(code, 200)
        self.assertEqual(status["task_id"], submitted["task_id"])

        code, cancelled = _request(self.base, "POST", "/v1/jarvis/link/tasks/" + key + "/cancel", {}, token)
        self.assertEqual(code, 200)
        self.assertEqual(cancelled["state"], "cancelled")

    def test_route_allowlist_body_limits_and_device_binding(self):
        device_id, token = self._pair()
        code, _ = _request(self.base, "GET", "/v1/jarvis/raw/config", token=token)
        self.assertEqual(code, 404)

        body = {
            "objective": "Do a safe task",
            "capability_scope": ["development"],
            "idempotency_key": "android-request-000002",
            "requester_device_id": device_id,
        }
        code, _ = _request(self.base, "POST", "/v1/jarvis/link/tasks", body, token)
        self.assertEqual(code, 403)

        body["capability_scope"] = ["assistant"]
        body["requester_device_id"] = "f" * 32
        code, _ = _request(self.base, "POST", "/v1/jarvis/link/tasks", body, token)
        self.assertEqual(code, 403)

        body["requester_device_id"] = device_id
        body["objective"] = "x" * 9000
        code, _ = _request(self.base, "POST", "/v1/jarvis/link/tasks", body, token)
        self.assertEqual(code, 400)

        body["objective"] = "Continue the earlier Android chat"
        body["conversation_id"] = "c" * 32
        code, detail = _request(self.base, "POST", "/v1/jarvis/link/tasks", body, token)
        self.assertEqual(code, 422)
        self.assertIn("standalone task", detail["error"])

    def test_partial_body_times_out_and_listener_recovers(self):
        with socket.create_connection(self.server.address, timeout=2) as sock:
            sock.settimeout(2)
            sock.sendall(
                b"POST /v1/jarvis/pair/claim HTTP/1.1\r\n"
                b"Host: 127.0.0.1\r\n"
                b"Content-Type: application/json\r\n"
                b"Content-Length: 40\r\n\r\n{}"
            )
            response = sock.recv(4096)
        self.assertIn(b"408", response)
        code, _ = _request(self.base, "GET", "/v1/jarvis/system/info")
        self.assertEqual(code, 401)

    def test_development_scope_requires_owner_grant_and_uses_restricted_builder(self):
        device_id, token = self._pair()
        key = "android-development-0001"
        body = {
            "objective": "Create a small HTML landing page",
            "capability_scope": ["development"],
            "idempotency_key": key,
            "requester_device_id": device_id,
        }
        code, denied = _request(self.base, "POST", "/v1/jarvis/link/tasks", body, token)
        self.assertEqual(code, 403)
        self.assertEqual(self.dev_build_calls, [])

        self.authority.grant_scope(device_id, "development")
        code, accepted = _request(self.base, "POST", "/v1/jarvis/link/tasks", body, token)
        self.assertEqual(code, 202)
        self.assertRegex(accepted["task_id"], r"^[0-9a-f]{32}$")
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            status_code, status = _request(
                self.base, "GET", "/v1/jarvis/link/tasks/" + key, token=token)
            if status.get("state") == "completed":
                break
            time.sleep(0.02)
        self.assertEqual(status_code, 200)
        self.assertEqual(status["task_id"], accepted["task_id"])
        self.assertEqual(status["state"], "completed")
        self.assertEqual(len(self.dev_build_calls), 1)
        call_args = self.dev_build_calls[0][2]
        self.assertTrue(call_args["approved"])
        self.assertEqual(call_args["approved_root"],
                         (Path(self.tmp.name) / "JarvisProjects").resolve())


if __name__ == "__main__":
    unittest.main()
