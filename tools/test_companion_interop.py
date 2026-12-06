"""Contract checks against the existing Android companion client.

Known, deliberate gaps are encoded in named tests: the desktop exposes only
assistant/read-only scopes (not Android's optional development scope), ignores
optional conversation IDs, and emits task events using Mark's public projection
shape rather than the richer mobile TaskEvent schema. The current assistant
task flow itself remains usable.
"""
from __future__ import annotations

import base64
import json
import tempfile
import unittest
from pathlib import Path
from urllib.request import Request, urlopen
from urllib.error import HTTPError

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from core.companion.http_server import start_companion_http_server
from core.companion.pairing import PairingAuthority, _canonical
from core.tasks.companion import CompanionTaskAdapter
from core.tasks.engine import TaskEngine


class _TestSecretStore:
    def available(self):
        return True

    def is_protected(self, value):
        return str(value).startswith("fixture:")

    def protect(self, value, name):
        return "fixture:" + base64.b64encode((name + "\0" + value).encode()).decode()

    def reveal(self, value, name):
        if not self.is_protected(value):
            return ""
        key, _, clear = base64.b64decode(value.split(":", 1)[1]).decode().partition("\0")
        return clear if key == name else ""


def _http(base, method, path, body=None, token=None):
    headers = {}
    raw = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        raw = json.dumps(body).encode()
    if token:
        headers["Authorization"] = "Bearer " + token
    request = Request(base + path, data=raw, headers=headers, method=method)
    try:
        with urlopen(request, timeout=3) as response:
            return response.status, json.loads(response.read())
    except HTTPError as error:
        return error.code, json.loads(error.read())


class AndroidCompanionInteropTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        agent_dir = Path(__file__).resolve().parent.parent / "agents"
        self.engine = TaskEngine(
            self.root / "tasks", self.root / "reports", [agent_dir], autostart=False,
            context_fn=lambda: {"assistant_name": "Mark", "user_name": "", "language": ""},
            ask_fn=lambda *_: {"text": "No provider call is made in this contract test."},
        )
        self.authority = PairingAuthority(self.root / "pairing", secret_store=_TestSecretStore())
        self.adapter = CompanionTaskAdapter(self.engine, self.root / "pairing" / "requests.sqlite3")
        self.server = start_companion_http_server(
            self.authority, self.adapter, enabled=True, host="127.0.0.1", port=0)
        host, port = self.server.address
        self.base = f"http://{host}:{port}"

    def tearDown(self):
        self.server.close()
        self.tmp.cleanup()

    @staticmethod
    def _device_key():
        key = ec.generate_private_key(ec.SECP256R1())
        der = key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        return key, base64.b64encode(der).decode("ascii")

    @staticmethod
    def _sign(key, value):
        sig = key.sign(value.encode(), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(sig).decode("ascii")

    def _paired(self):
        invitation = self.authority.create_invitation(self.base)
        phone_key, phone_public = self._device_key()
        fields = {key: value for key, value in invitation.items() if key != "server_signature"}
        server_key = serialization.load_der_public_key(base64.b64decode(invitation["server_public_key"]))
        server_key.verify(base64.b64decode(invitation["server_signature"]),
                          _canonical(fields), ec.ECDSA(hashes.SHA256()))
        code, pending = _http(self.base, "POST", "/v1/jarvis/pair/complete", {
            "invitation_id": invitation["invitation_id"], "device_name": "Android device",
            "public_key": phone_public, "signature": self._sign(phone_key, invitation["challenge"]),
        })
        self.assertEqual(code, 202)
        self.assertEqual(pending["status"], "PENDING_CONFIRMATION")
        code, status = _http(
            self.base, "GET", "/v1/jarvis/pair/status/" + invitation["invitation_id"])
        self.assertEqual(code, 200)
        self.assertEqual(status["status"], "PENDING_CONFIRMATION")
        approved = self.authority.approve(invitation["invitation_id"], approved=True)
        code, claimed = _http(self.base, "POST", "/v1/jarvis/pair/claim", {
            "invitation_id": invitation["invitation_id"],
            "signature": self._sign(phone_key, approved["claim_challenge"]),
        })
        self.assertEqual(code, 200)
        return pending["device_id"], claimed["access_token"]

    def test_invitation_fields_and_signature_match_android_v1(self):
        invitation = self.authority.create_invitation(self.base)
        android_v1_fields = {
            "protocol", "server_url", "server_fingerprint", "server_public_key",
            "invitation_id", "challenge", "expires_at", "server_signature",
        }
        self.assertEqual(set(invitation), android_v1_fields)
        self.assertEqual(invitation["protocol"], "openjarvis-pairing-v1")
        self.assertEqual(invitation["server_url"], self.base)
        self.assertRegex(invitation["server_fingerprint"], r"^sha256:[0-9a-f]{64}$")
        self.assertRegex(invitation["invitation_id"], r"^[0-9a-f]{32}$")
        self.assertGreaterEqual(len(invitation["challenge"]), 16)
        self.assertLessEqual(len(invitation["challenge"]), 512)
        fields = {key: value for key, value in invitation.items() if key != "server_signature"}
        server_key = serialization.load_der_public_key(base64.b64decode(invitation["server_public_key"]))
        server_key.verify(base64.b64decode(invitation["server_signature"]),
                          _canonical(fields), ec.ECDSA(hashes.SHA256()))

    def test_android_assistant_submission_and_status_shapes_match(self):
        device, token = self._paired()
        idempotency_key = "interop-request-000001"
        body = {
            "objective": "Prepare a concise checklist",
            "capability_scope": ["assistant"],
            "idempotency_key": idempotency_key,
            "requester_device_id": device,
        }
        code, result = _http(self.base, "POST", "/v1/jarvis/link/tasks?mode=async", body, token)
        self.assertEqual(code, 202)
        self.assertTrue({"task_id", "state", "summary"}.issubset(result))
        self.assertRegex(result["task_id"], r"^[0-9a-f]{32}$")
        self.assertIn("result_text", result)
        self.assertIn("result_digest", result)

        code, status = _http(
            self.base, "GET", "/v1/jarvis/link/tasks/" + idempotency_key, token=token)
        self.assertEqual(code, 200)
        self.assertEqual(status["task_id"], result["task_id"])

        code, details = _http(
            self.base, "GET", "/v1/jarvis/tasks/" + result["task_id"], token=token)
        self.assertEqual(code, 200)
        self.assertEqual(details["task"]["id"], result["task_id"])
        self.assertIn("events", details)

    def test_android_development_scope_requires_an_owner_grant(self):
        device, token = self._paired()
        body = {
            "objective": "Create a project",
            "capability_scope": ["development"],
            "idempotency_key": "interop-development-0001",
            "requester_device_id": device,
        }
        code, response = _http(self.base, "POST", "/v1/jarvis/link/tasks", body, token)
        self.assertEqual(code, 403)
        self.assertIn("development capability", response["error"])

    def test_optional_conversation_id_is_rejected_until_context_continuity_exists(self):
        device, token = self._paired()
        conversation_id = "c" * 32
        key = "interop-conversation-0001"
        code, result = _http(self.base, "POST", "/v1/jarvis/link/tasks", {
            "objective": "Continue the conversation",
            "capability_scope": ["assistant"],
            "idempotency_key": key,
            "requester_device_id": device,
            "conversation_id": conversation_id,
        }, token)
        self.assertEqual(code, 422)
        self.assertIn("standalone task", result["error"])
        self.assertFalse(any(task.get("companion_request", {}).get("idempotency_key") == key
                             for task in self.engine.store.all()))

    def test_android_task_detail_event_projection_uses_mobile_parser_fields(self):
        device, token = self._paired()
        key = "interop-events-000001"
        _, result = _http(self.base, "POST", "/v1/jarvis/link/tasks", {
            "objective": "Record a progress event",
            "capability_scope": ["assistant"],
            "idempotency_key": key,
            "requester_device_id": device,
        }, token)
        internal = next(task for task in self.engine.store.all()
                        if task.get("companion_request", {}).get("idempotency_key") == key)
        self.engine.store.mutate(internal["id"], lambda task: task["events"].append(
            {"t": 1_800_000_000, "kind": "progress", "text": "Searching official docs."}))
        code, detail = _http(
            self.base, "GET", "/v1/jarvis/tasks/" + result["task_id"], token=token)
        self.assertEqual(code, 200)
        event = detail["events"][0]
        self.assertEqual(event["event_type"], "progress")
        self.assertEqual(event["created_at"], "2027-01-15T08:00:00+00:00")
        self.assertEqual(event["message"], "Searching official docs.")
        self.assertEqual(event["payload"]["step"], "Searching official docs.")
        self.assertIsInstance(event["seq"], int)


if __name__ == "__main__":
    unittest.main()
