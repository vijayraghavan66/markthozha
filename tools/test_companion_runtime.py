"""Lifecycle tests for the explicitly enabled companion composition root."""
from __future__ import annotations

import base64
import socket
import tempfile
import unittest
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from core.companion.runtime import start_companion_runtime
from core.tasks.engine import TaskEngine


class _SecretStore:
    def available(self):
        return True

    def is_protected(self, value):
        return str(value).startswith("test-protected:")

    def protect(self, value, name):
        raw = base64.b64encode((name + "\0" + value).encode()).decode()
        return "test-protected:" + raw

    def reveal(self, value, name):
        if not self.is_protected(value):
            return ""
        raw = base64.b64decode(value.split(":", 1)[1]).decode()
        key, _, clear = raw.partition("\0")
        return clear if key == name else ""


class CompanionRuntimeTests(unittest.TestCase):
    def _engine(self, root):
        agent_dir = Path(__file__).resolve().parent.parent / "agents"
        return TaskEngine(root / "tasks", root / "reports", [agent_dir], autostart=False,
                          context_fn=lambda: {"assistant_name": "Mark", "user_name": "", "language": ""})

    def test_disabled_default_has_no_filesystem_or_listener_side_effects(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "not-created"
            result = start_companion_runtime(data_root=root, task_engine=object(),
                                             secret_store=object())
            self.assertIsNone(result)
            self.assertFalse(root.exists())

    def test_enabled_runtime_is_loopback_only_owner_manageable_and_closes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = self._engine(root)
            runtime = start_companion_runtime(
                enabled=True, data_root=root, host="127.0.0.1", port=0,
                task_engine=engine, secret_store=_SecretStore(),
            )
            self.assertEqual(runtime.server.address[0], "127.0.0.1")
            invitation = runtime.create_invitation()
            self.assertEqual(invitation["server_url"],
                             f"http://127.0.0.1:{runtime.server.address[1]}")

            phone = ec.generate_private_key(ec.SECP256R1())
            public_der = phone.public_key().public_bytes(
                serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
            proof = phone.sign(invitation["challenge"].encode(), ec.ECDSA(hashes.SHA256()))
            pending = runtime.authority.complete_pairing(
                invitation["invitation_id"], "Test Android", base64.b64encode(public_der).decode(),
                base64.b64encode(proof).decode(),
            )
            self.assertEqual(runtime.pending_devices()[0]["device_id"], pending["device_id"])
            self.assertEqual(runtime.devices(), [])
            approved = runtime.approve(invitation["invitation_id"])
            self.assertEqual(approved["status"], "APPROVED")
            claim_proof = phone.sign(approved["claim_challenge"].encode(), ec.ECDSA(hashes.SHA256()))
            runtime.authority.claim(invitation["invitation_id"], base64.b64encode(claim_proof).decode())
            devices = runtime.devices()
            self.assertEqual(devices[0]["device_id"], pending["device_id"])
            self.assertEqual(devices[0]["scopes"], ["assistant"])
            self.assertNotIn("token_sha256", devices[0])
            self.assertNotIn("public_key", devices[0])
            runtime.task_adapter.submit(
                pending["device_id"], "runtime-assistant-0001", "Research a public topic")
            self.assertTrue(runtime.grant_development(pending["device_id"]))
            self.assertIn("development", runtime.devices()[0]["scopes"])
            self.assertTrue(runtime.revoke_development(pending["device_id"]))
            self.assertNotIn("development", runtime.devices()[0]["scopes"])
            # Removing only the development scope must not cancel independent
            # assistant/research work owned by the same still-paired device.
            self.assertEqual(runtime.task_adapter.get(
                pending["device_id"], "runtime-assistant-0001")["state"], "queued")
            self.assertTrue(runtime.revoke_device(pending["device_id"]))
            self.assertTrue(runtime.devices()[0]["revoked"])
            self.assertEqual(runtime.task_adapter.get(
                pending["device_id"], "runtime-assistant-0001")["state"], "cancelled")
            engine._dispatch()
            self.assertEqual(runtime.task_adapter.get(
                pending["device_id"], "runtime-assistant-0001")["state"], "cancelled")

            host, port = runtime.server.address
            runtime.close()
            self.assertFalse(runtime.server.thread.is_alive())
            with self.assertRaises(OSError):
                with socket.create_connection((host, port), timeout=0.25):
                    pass

    def test_non_loopback_start_is_rejected_before_returning_runtime(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaises(ValueError):
                start_companion_runtime(
                    enabled=True, data_root=root, host="0.0.0.0", port=0,
                    task_engine=self._engine(root), secret_store=_SecretStore(),
                )
            self.assertFalse((root / "companion").exists())


if __name__ == "__main__":
    unittest.main()
