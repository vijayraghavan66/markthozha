"""Tests for signed invitations and owner-approved companion credentials."""
from __future__ import annotations

import base64
import sqlite3
import tempfile
import unittest
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from core.companion.pairing import PairingAuthority, PairingError, _canonical


class _TestSecretStore:
    """Ephemeral reversible stand-in; production uses core.secretstore."""
    def __init__(self, available=True):
        self._available = available

    def available(self):
        return self._available

    def protect(self, value, name):
        payload = base64.b64encode((name + "\0" + value).encode()).decode()
        return "test-protected:" + payload if self._available else value

    def is_protected(self, value):
        return str(value).startswith("test-protected:")

    def reveal(self, value, name):
        if not self.is_protected(value):
            return ""
        raw = base64.b64decode(value.split(":", 1)[1]).decode()
        prefix, _, result = raw.partition("\0")
        return result if prefix == name else ""


class _Clock:
    def __init__(self, value=1_800_000_000.0):
        self.value = value

    def __call__(self):
        return self.value


class CompanionPairingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "companion"
        self.secrets = _TestSecretStore()
        self.clock = _Clock()
        self.authority = PairingAuthority(
            self.root, secret_store=self.secrets, clock=self.clock,
        )
        self.phone_key = ec.generate_private_key(ec.SECP256R1())
        self.phone_der = self.phone_key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        self.phone_b64 = base64.b64encode(self.phone_der).decode("ascii")

    def tearDown(self):
        self.tmp.cleanup()

    def _signed(self, key, challenge):
        signature = key.sign(challenge.encode("utf-8"), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(signature).decode("ascii")

    def _pending(self, name="Pixel 9"):
        invitation = self.authority.create_invitation("http://127.0.0.1:8765")
        signed_fields = {k: v for k, v in invitation.items() if k != "server_signature"}
        public_key = serialization.load_der_public_key(
            base64.b64decode(invitation["server_public_key"]))
        public_key.verify(
            base64.b64decode(invitation["server_signature"]), _canonical(signed_fields),
            ec.ECDSA(hashes.SHA256()),
        )
        result = self.authority.complete_pairing(
            invitation["invitation_id"], name, self.phone_b64,
            self._signed(self.phone_key, invitation["challenge"]),
        )
        return invitation, result

    def test_signed_invitation_requires_owner_approval_then_claim(self):
        invitation, pending = self._pending()
        self.assertEqual(pending["status"], "PENDING_CONFIRMATION")
        self.assertNotIn("access_token", pending)
        self.assertNotIn("access_token", self.authority.status(invitation["invitation_id"]))
        pending_devices = self.authority.pending_devices()
        self.assertEqual(pending_devices[0]["device_id"], pending["device_id"])
        self.assertNotIn("device_public_key", pending_devices[0])
        with self.assertRaises(PairingError):
            self.authority.claim(
                invitation["invitation_id"], self._signed(self.phone_key, invitation["challenge"]),
            )

        approved = self.authority.approve(invitation["invitation_id"], approved=True)
        self.assertEqual(approved["status"], "APPROVED")
        claim = self.authority.claim(
            invitation["invitation_id"], self._signed(self.phone_key, approved["claim_challenge"]),
        )
        self.assertEqual(claim["device_id"], pending["device_id"])
        self.assertEqual(self.authority.authenticate(claim["access_token"]).device_id,
                         pending["device_id"])
        replay = self.authority.claim(
            invitation["invitation_id"], self._signed(self.phone_key, approved["claim_challenge"]),
        )
        self.assertEqual(replay["access_token"], claim["access_token"])

        db = sqlite3.connect(self.authority.database_path)
        try:
            stored = db.execute("SELECT token_sha256, token_cipher FROM devices").fetchone()
        finally:
            db.close()
        self.assertNotEqual(stored[0], claim["access_token"])
        self.assertNotIn(claim["access_token"], stored[1])

        self.assertTrue(self.authority.revoke(pending["device_id"]))
        self.assertIsNone(self.authority.authenticate(claim["access_token"]))

    def test_duplicate_complete_is_idempotent_but_another_key_is_rejected(self):
        invitation, first = self._pending()
        same = self.authority.complete_pairing(
            invitation["invitation_id"], "Pixel 9", self.phone_b64,
            self._signed(self.phone_key, invitation["challenge"]),
        )
        self.assertEqual(first["device_id"], same["device_id"])
        another_key = ec.generate_private_key(ec.SECP256R1())
        another_der = another_key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        with self.assertRaises(PairingError):
            self.authority.complete_pairing(
                invitation["invitation_id"], "Other phone",
                base64.b64encode(another_der).decode(),
                self._signed(another_key, invitation["challenge"]),
            )

    def test_expiry_invalid_proofs_and_device_names_fail_closed(self):
        invitation = self.authority.create_invitation("http://127.0.0.1:8765")
        self.clock.value += 601
        with self.assertRaises(PairingError):
            self.authority.complete_pairing(
                invitation["invitation_id"], "Pixel", self.phone_b64,
                self._signed(self.phone_key, invitation["challenge"]),
            )

        with self.assertRaises(PairingError):
            self.authority.create_invitation("http://192.168.1.2:8000")
        with self.assertRaises(PairingError):
            self.authority.create_invitation("http://127.0.0.1:8000/path")

        self.clock.value += 1
        invitation = self.authority.create_invitation("http://127.0.0.1:8765")
        with self.assertRaises(PairingError):
            self.authority.complete_pairing(
                invitation["invitation_id"], "Pixel\nInjected", self.phone_b64,
                self._signed(self.phone_key, invitation["challenge"]),
            )
        with self.assertRaises(PairingError):
            self.authority.complete_pairing(
                invitation["invitation_id"], "Pixel", self.phone_b64,
                self._signed(self.phone_key, "wrong challenge"),
            )

    def test_host_signing_identity_survives_restart_and_stays_protected(self):
        identity_path = self.authority.identity_path
        text = identity_path.read_text(encoding="utf-8")
        self.assertNotIn("BEGIN PRIVATE KEY", text)
        self.assertEqual(identity_path.stat().st_mode & 0o777, 0o600)
        restarted = PairingAuthority(self.root, secret_store=self.secrets, clock=self.clock)
        self.assertEqual(restarted.fingerprint, self.authority.fingerprint)
        invitation = restarted.create_invitation("http://127.0.0.1:8765")
        self.assertEqual(invitation["server_fingerprint"], self.authority.fingerprint)

    def test_pairing_fails_if_os_backed_secret_storage_is_unavailable(self):
        other_root = Path(self.tmp.name) / "no-keyring"
        with self.assertRaises(PairingError):
            PairingAuthority(other_root, secret_store=_TestSecretStore(available=False), clock=self.clock)
if __name__ == "__main__":
    unittest.main()
