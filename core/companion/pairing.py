"""Local, owner-approved pairing authority for the Android companion.

This module creates no listener and performs no LAN discovery. A future
transport must expose invitation status/complete/claim only on the selected
local path, and must call ``approve`` only from the desktop owner's UI.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import threading
import time
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlsplit


_PROTOCOL = "openjarvis-pairing-v1"
_INVITATION_TTL = 10 * 60
_CLAIM_TTL = 2 * 60
_TOKEN_TTL = 90 * 24 * 60 * 60
_DEVICE_ID = re.compile(r"^[0-9a-f]{32}$")
_SHA256 = re.compile(r"^sha256:[0-9a-f]{64}$")
_MAX_NAME_BYTES = 64


class PairingError(ValueError):
    """A malformed, expired, unauthorized, or already-used pairing operation."""


@dataclass(frozen=True)
class CompanionPrincipal:
    """Authenticated companion identity returned after token verification."""

    device_id: str
    device_name: str
    scopes: tuple[str, ...] = ("assistant",)


def _b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def _unb64(value: str) -> bytes:
    return base64.b64decode(str(value or ""), validate=True)


def _utc(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).isoformat().replace("+00:00", "Z")


def _canonical(fields: dict[str, str]) -> bytes:
    # Matches the Android parser's sorted compact JSON serializer.
    normalized = {str(k): str(v) for k, v in fields.items()}
    return json.dumps(normalized, sort_keys=True, separators=(",", ":"),
                      ensure_ascii=False).encode("utf-8")


def _private_loopback_url(value: str) -> str:
    parsed = urlsplit(str(value or "").strip())
    if (parsed.scheme != "http" or parsed.hostname not in ("127.0.0.1", "localhost")
            or parsed.username or parsed.password or parsed.query or parsed.fragment
            or parsed.path not in ("", "/") or not parsed.port):
        raise PairingError("USB pairing requires a loopback HTTP URL with an explicit port")
    if not 1 <= parsed.port <= 65535:
        raise PairingError("the loopback port is invalid")
    host = "127.0.0.1" if parsed.hostname == "localhost" else parsed.hostname
    return f"http://{host}:{parsed.port}"


def _crypto():
    try:
        from cryptography import x509
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import ec
    except ImportError as exc:
        raise RuntimeError("the cryptography package is required for companion pairing") from exc
    return x509, hashes, serialization, ec


class PairingAuthority:
    """Signs short-lived pairing QR payloads and issues revocable device tokens.

    ``secret_store`` must be the OS-backed ``core.secretstore`` interface.
    When its key is unavailable, this class refuses to create/open the host
    identity instead of writing a plaintext signing key or credential.
    """

    def __init__(self, root: str | Path, *, secret_store=None, clock=time.time):
        self.root = Path(root).expanduser()
        if self.root.is_symlink():
            raise PairingError("the pairing data directory must not be a symlink")
        self.root.mkdir(parents=True, exist_ok=True, mode=0o700)
        try:
            os.chmod(self.root, 0o700)
        except OSError:
            pass
        self.identity_path = self.root / "host-identity.json"
        self.database_path = self.root / "pairing.sqlite3"
        self._secret_store = secret_store
        if self._secret_store is None:
            from core import secretstore
            self._secret_store = secretstore
        self._clock = clock
        self._lock = threading.RLock()
        self._private_key, self.public_key_der, self.fingerprint = self._load_or_create_identity()
        if self.database_path.is_symlink():
            raise PairingError("the pairing database must not be a symlink")
        with self._connection() as db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS invitations (
                    invitation_id TEXT PRIMARY KEY,
                    challenge TEXT NOT NULL,
                    expires_at REAL NOT NULL,
                    state TEXT NOT NULL,
                    device_id TEXT NOT NULL DEFAULT '',
                    device_name TEXT NOT NULL DEFAULT '',
                    device_public_key BLOB,
                    device_fingerprint TEXT NOT NULL DEFAULT '',
                    claim_challenge TEXT NOT NULL DEFAULT '',
                    claim_expires_at REAL NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                )
            """)
            db.execute("""
                CREATE TABLE IF NOT EXISTS devices (
                    device_id TEXT PRIMARY KEY,
                    device_name TEXT NOT NULL,
                    public_key BLOB NOT NULL,
                    fingerprint TEXT NOT NULL,
                    token_sha256 TEXT NOT NULL,
                    token_cipher TEXT NOT NULL,
                    token_expires_at REAL NOT NULL,
                    revoked_at REAL NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                )
            """)
            db.execute("""
                CREATE TABLE IF NOT EXISTS device_scopes (
                    device_id TEXT NOT NULL,
                    scope TEXT NOT NULL,
                    granted_at REAL NOT NULL,
                    revoked_at REAL NOT NULL DEFAULT 0,
                    PRIMARY KEY (device_id, scope),
                    FOREIGN KEY(device_id) REFERENCES devices(device_id) ON DELETE CASCADE
                )
            """)
            # Existing pairings receive the least-privilege ordinary companion
            # scope. Development is always a separate local-owner grant.
            for (device_id,) in db.execute("SELECT device_id FROM devices").fetchall():
                db.execute(
                    "INSERT OR IGNORE INTO device_scopes(device_id, scope, granted_at, revoked_at) "
                    "VALUES (?, 'assistant', ?, 0)",
                    (device_id, float(self._clock())),
                )

    def _connect(self):
        db = sqlite3.connect(self.database_path, timeout=5.0, isolation_level=None)
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA synchronous=FULL")
        db.execute("PRAGMA foreign_keys=ON")
        try:
            os.chmod(self.database_path, 0o600)
        except OSError:
            pass
        return db

    @contextmanager
    def _connection(self):
        db = self._connect()
        try:
            yield db
        finally:
            db.close()

    def _load_or_create_identity(self):
        if not self._secret_store.available():
            raise PairingError("OS-backed credential storage is unavailable; pairing is disabled")
        _x509, _hashes, serialization, ec = _crypto()
        if self.identity_path.is_symlink():
            raise PairingError("the host identity file must not be a symlink")
        if self.identity_path.exists():
            try:
                record = json.loads(self.identity_path.read_text(encoding="utf-8"))
                encrypted = str(record["private_key"])
                pem = self._secret_store.reveal(encrypted, "companion-host-signing-key")
                if not pem:
                    raise ValueError("host key could not be opened")
                private_key = serialization.load_pem_private_key(pem.encode("ascii"), password=None)
                if (not isinstance(private_key, ec.EllipticCurvePrivateKey)
                        or not isinstance(private_key.curve, ec.SECP256R1)):
                    raise ValueError("host key is not P-256")
                public_der = private_key.public_key().public_bytes(
                    serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
                fingerprint = "sha256:" + hashlib.sha256(public_der).hexdigest()
                if record.get("fingerprint") != fingerprint or record.get("public_key") != _b64(public_der):
                    raise ValueError("stored host key fingerprint does not match")
                return private_key, public_der, fingerprint
            except Exception as exc:
                raise PairingError(f"the saved host pairing identity is unreadable ({type(exc).__name__})") from None

        private_key = ec.generate_private_key(ec.SECP256R1())
        public_der = private_key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        fingerprint = "sha256:" + hashlib.sha256(public_der).hexdigest()
        pem = private_key.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption()).decode("ascii")
        encrypted = self._secret_store.protect(pem, "companion-host-signing-key")
        if not self._secret_store.is_protected(encrypted):
            raise PairingError("OS-backed credential storage did not protect the host signing key")
        record = {"version": 1, "private_key": encrypted,
                  "public_key": _b64(public_der), "fingerprint": fingerprint}
        tmp = self.identity_path.with_name(self.identity_path.name + ".tmp")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as stream:
                json.dump(record, stream, separators=(",", ":"))
                stream.flush()
                os.fsync(stream.fileno())
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
        os.replace(tmp, self.identity_path)
        try:
            os.chmod(self.identity_path, 0o600)
        except OSError:
            pass
        return private_key, public_der, fingerprint

    def _load_phone_key(self, public_key_b64: str):
        _x509, _hashes, serialization, ec = _crypto()
        try:
            der = _unb64(public_key_b64)
            public_key = serialization.load_der_public_key(der)
        except Exception:
            raise PairingError("the phone signing public key is invalid") from None
        if (not isinstance(public_key, ec.EllipticCurvePublicKey)
                or not isinstance(public_key.curve, ec.SECP256R1)):
            raise PairingError("the phone signing key must use P-256")
        return public_key, der

    @staticmethod
    def _verify_signature(public_key, signature_b64: str, message: bytes) -> None:
        _x509, hashes, _serialization, ec = _crypto()
        try:
            signature = _unb64(signature_b64)
            public_key.verify(signature, message, ec.ECDSA(hashes.SHA256()))
        except Exception:
            raise PairingError("the phone's signature could not be verified") from None

    def create_invitation(self, server_url: str) -> dict[str, str]:
        """Create one short-lived, signed QR object; it contains no bearer token."""
        server_url = _private_loopback_url(server_url)
        now = float(self._clock())
        invitation_id = secrets.token_hex(16)
        challenge = secrets.token_urlsafe(32)
        fields = {
            "protocol": _PROTOCOL,
            "server_url": server_url,
            "server_fingerprint": self.fingerprint,
            "server_public_key": _b64(self.public_key_der),
            "invitation_id": invitation_id,
            "challenge": challenge,
            "expires_at": _utc(now + _INVITATION_TTL),
        }
        _x509, hashes, _serialization, ec = _crypto()
        signature = self._private_key.sign(_canonical(fields), ec.ECDSA(hashes.SHA256()))
        invitation = {**fields, "server_signature": _b64(signature)}
        with self._lock, self._connection() as db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("DELETE FROM invitations WHERE expires_at<? AND state IN ('ISSUED','REJECTED')",
                       (now,))
            db.execute("INSERT INTO invitations(invitation_id, challenge, expires_at, state, created_at) "
                       "VALUES (?, ?, ?, 'ISSUED', ?)",
                       (invitation_id, challenge, now + _INVITATION_TTL, now))
            db.execute("COMMIT")
        return invitation

    @staticmethod
    def _device_name(value: str) -> str:
        name = str(value or "").strip()
        try:
            size = len(name.encode("utf-8"))
        except UnicodeEncodeError:
            raise PairingError("the device name contains invalid Unicode") from None
        if not 1 <= size <= _MAX_NAME_BYTES or any(ord(ch) < 32 or ord(ch) == 127 for ch in name):
            raise PairingError("device name must be 1 to 64 UTF-8 bytes without control characters")
        return name

    def complete_pairing(self, invitation_id: str, device_name: str,
                         public_key_b64: str, signature_b64: str) -> dict:
        """Verify phone key possession and place it in pending owner review."""
        inv = str(invitation_id or "")
        name = self._device_name(device_name)
        public_key, public_der = self._load_phone_key(public_key_b64)
        device_id = hashlib.sha256(public_der).digest()[:16].hex()
        fingerprint = "SHA256:" + hashlib.sha256(public_der).hexdigest()[:24]
        now = float(self._clock())

        with self._lock, self._connection() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute(
                "SELECT challenge, expires_at, state, device_id, device_name, device_public_key "
                "FROM invitations WHERE invitation_id=?", (inv,),
            ).fetchone()
            if not row:
                db.execute("ROLLBACK")
                raise PairingError("the pairing invitation does not exist")
            challenge, expires, state, old_id, old_name, old_key = row
            if now >= float(expires):
                db.execute("UPDATE invitations SET state='EXPIRED' WHERE invitation_id=?", (inv,))
                db.execute("COMMIT")
                raise PairingError("the pairing invitation has expired")
            self._verify_signature(public_key, signature_b64, str(challenge).encode("utf-8"))
            if state != "ISSUED":
                if state == "PENDING_CONFIRMATION" and old_id == device_id and bytes(old_key or b"") == public_der:
                    db.execute("COMMIT")
                    return {"status": "PENDING_CONFIRMATION", "invitation_id": inv,
                            "device_id": device_id, "device_fingerprint": fingerprint}
                db.execute("ROLLBACK")
                raise PairingError("this invitation has already been used")
            db.execute(
                "UPDATE invitations SET state='PENDING_CONFIRMATION', device_id=?, device_name=?, "
                "device_public_key=?, device_fingerprint=? WHERE invitation_id=?",
                (device_id, name, public_der, fingerprint, inv),
            )
            db.execute("COMMIT")
        return {"status": "PENDING_CONFIRMATION", "invitation_id": inv,
                "device_id": device_id, "device_fingerprint": fingerprint}

    def status(self, invitation_id: str) -> dict:
        inv = str(invitation_id or "")
        now = float(self._clock())
        with self._lock, self._connection() as db:
            row = db.execute(
                "SELECT state, expires_at, claim_challenge, claim_expires_at, device_name "
                "FROM invitations WHERE invitation_id=?", (inv,),
            ).fetchone()
            if not row:
                raise PairingError("the pairing invitation does not exist")
            state, expires, claim_challenge, claim_expires, name = row
            if state in ("ISSUED", "PENDING_CONFIRMATION") and now >= float(expires):
                db.execute("UPDATE invitations SET state='EXPIRED' WHERE invitation_id=?", (inv,))
                state = "EXPIRED"
            if state == "APPROVED" and now >= float(claim_expires):
                db.execute("UPDATE invitations SET state='EXPIRED' WHERE invitation_id=?", (inv,))
                state = "EXPIRED"
        result = {"status": state, "invitation_id": inv}
        if state == "APPROVED":
            result["claim_challenge"] = str(claim_challenge)
        if name:
            result["device_name"] = str(name)
        return result

    def approve(self, invitation_id: str, *, approved: bool) -> dict:
        """Owner UI action. Never expose this method through the LAN gateway."""
        inv = str(invitation_id or "")
        now = float(self._clock())
        with self._lock, self._connection() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute("SELECT state, expires_at FROM invitations WHERE invitation_id=?",
                             (inv,)).fetchone()
            if not row:
                db.execute("ROLLBACK")
                raise PairingError("the pairing invitation does not exist")
            state, expires = row
            if state != "PENDING_CONFIRMATION" or now >= float(expires):
                db.execute("ROLLBACK")
                raise PairingError("there is no pending device approval for this invitation")
            if approved:
                challenge = secrets.token_urlsafe(32)
                claim_expiry = now + _CLAIM_TTL
                db.execute("UPDATE invitations SET state='APPROVED', claim_challenge=?, "
                           "claim_expires_at=? WHERE invitation_id=?",
                           (challenge, claim_expiry, inv))
                status = "APPROVED"
            else:
                db.execute("UPDATE invitations SET state='REJECTED' WHERE invitation_id=?", (inv,))
                challenge, status = "", "REJECTED"
            db.execute("COMMIT")
        result = {"status": status, "invitation_id": inv}
        if challenge:
            result["claim_challenge"] = challenge
        return result

    def claim(self, invitation_id: str, signature_b64: str) -> dict:
        """Complete an owner-approved claim and return the token only to this phone."""
        inv = str(invitation_id or "")
        now = float(self._clock())
        with self._lock, self._connection() as db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute(
                "SELECT state, device_id, device_name, device_public_key, device_fingerprint, "
                "claim_challenge, claim_expires_at FROM invitations WHERE invitation_id=?", (inv,),
            ).fetchone()
            if not row:
                db.execute("ROLLBACK")
                raise PairingError("the pairing invitation does not exist")
            state, device_id, name, key_der, fingerprint, challenge, claim_expires = row
            if state not in ("APPROVED", "CLAIMED") or now >= float(claim_expires):
                db.execute("ROLLBACK")
                raise PairingError("the owner-approved claim has expired or is unavailable")
            serialization = _crypto()[2]
            try:
                public_key = serialization.load_der_public_key(bytes(key_der))
            except Exception:
                db.execute("ROLLBACK")
                raise PairingError("the enrolled phone key is unreadable") from None
            self._verify_signature(public_key, signature_b64, str(challenge).encode("utf-8"))

            if state == "CLAIMED":
                token_row = db.execute(
                    "SELECT token_cipher, token_expires_at, revoked_at FROM devices WHERE device_id=?",
                    (device_id,),
                ).fetchone()
                if not token_row or float(token_row[2]) or now >= float(token_row[1]):
                    db.execute("ROLLBACK")
                    raise PairingError("the device credential is no longer available")
                token = self._secret_store.reveal(token_row[0], f"companion-device-token:{device_id}")
                if not token:
                    db.execute("ROLLBACK")
                    raise PairingError("the device credential could not be reopened from OS storage")
                db.execute("COMMIT")
                return {"access_token": token, "device_id": device_id,
                        "expires_at": _utc(float(token_row[1]))}

            token = secrets.token_urlsafe(32)
            token_hash = hashlib.sha256(token.encode("utf-8")).hexdigest()
            encrypted = self._secret_store.protect(token, f"companion-device-token:{device_id}")
            if not self._secret_store.is_protected(encrypted):
                db.execute("ROLLBACK")
                raise PairingError("OS-backed credential storage did not protect the device token")
            token_expiry = now + _TOKEN_TTL
            db.execute("DELETE FROM device_scopes WHERE device_id=?", (device_id,))
            db.execute(
                "INSERT OR REPLACE INTO devices(device_id, device_name, public_key, fingerprint, "
                "token_sha256, token_cipher, token_expires_at, revoked_at, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)",
                (device_id, name, key_der, fingerprint, token_hash, encrypted, token_expiry, now),
            )
            db.execute(
                "INSERT OR REPLACE INTO device_scopes(device_id, scope, granted_at, revoked_at) "
                "VALUES (?, 'assistant', ?, 0)", (device_id, now),
            )
            db.execute("UPDATE invitations SET state='CLAIMED' WHERE invitation_id=?", (inv,))
            db.execute("COMMIT")
        return {"access_token": token, "device_id": device_id,
                "expires_at": _utc(token_expiry)}

    def authenticate(self, token: str) -> CompanionPrincipal | None:
        raw = str(token or "")
        if not 32 <= len(raw) <= 256:
            return None
        token_hash = hashlib.sha256(raw.encode("utf-8")).hexdigest()
        now = float(self._clock())
        with self._connection() as db:
            row = db.execute(
                "SELECT device_id, device_name, token_sha256, token_expires_at, revoked_at "
                "FROM devices WHERE token_sha256=?", (token_hash,),
            ).fetchone()
        if not row:
            return None
        device_id, name, stored_hash, expires, revoked = row
        if (not hmac.compare_digest(token_hash, str(stored_hash))
                or float(revoked) or now >= float(expires)):
            return None
        with self._connection() as db:
            scopes = tuple(row[0] for row in db.execute(
                "SELECT scope FROM device_scopes WHERE device_id=? AND revoked_at=0 ORDER BY scope",
                (device_id,),
            ).fetchall())
        return CompanionPrincipal(device_id, name, scopes)

    def revoke(self, device_id: str) -> bool:
        device = str(device_id or "").lower()
        if not _DEVICE_ID.fullmatch(device):
            raise PairingError("the device identity is invalid")
        with self._connection() as db:
            cursor = db.execute(
                "UPDATE devices SET revoked_at=? WHERE device_id=? AND revoked_at=0",
                (float(self._clock()), device),
            )
            if cursor.rowcount == 1:
                db.execute("UPDATE device_scopes SET revoked_at=? WHERE device_id=? AND revoked_at=0",
                           (float(self._clock()), device))
        return cursor.rowcount == 1

    def grant_scope(self, device_id: str, scope: str) -> bool:
        """Grant only the elevated development capability through owner UI."""
        device = str(device_id or "").lower()
        capability = str(scope or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device) or capability != "development":
            raise PairingError("only the development capability can be granted here")
        now = float(self._clock())
        with self._connection() as db:
            active = db.execute(
                "SELECT 1 FROM devices WHERE device_id=? AND revoked_at=0 AND token_expires_at>?",
                (device, now),
            ).fetchone()
            if not active:
                raise PairingError("active, unexpired paired device was not found")
            db.execute(
                "INSERT INTO device_scopes(device_id, scope, granted_at, revoked_at) "
                "VALUES (?, 'development', ?, 0) ON CONFLICT(device_id, scope) DO UPDATE SET "
                "granted_at=excluded.granted_at, revoked_at=0", (device, now),
            )
        return True

    def revoke_scope(self, device_id: str, scope: str) -> bool:
        device = str(device_id or "").lower()
        capability = str(scope or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device) or capability != "development":
            raise PairingError("only the development capability can be revoked here")
        with self._connection() as db:
            cursor = db.execute(
                "UPDATE device_scopes SET revoked_at=? WHERE device_id=? AND scope='development' "
                "AND revoked_at=0", (float(self._clock()), device),
            )
        return cursor.rowcount == 1

    def has_scope(self, device_id: str, scope: str) -> bool:
        device = str(device_id or "").lower()
        capability = str(scope or "").strip().lower()
        if not _DEVICE_ID.fullmatch(device) or not capability:
            return False
        with self._connection() as db:
            return bool(db.execute(
                "SELECT 1 FROM device_scopes s JOIN devices d USING(device_id) "
                "WHERE s.device_id=? AND s.scope=? AND s.revoked_at=0 AND d.revoked_at=0 "
                "AND d.token_expires_at>?", (device, capability, float(self._clock())),
            ).fetchone())

    def pending_devices(self) -> list[dict]:
        now = float(self._clock())
        with self._connection() as db:
            rows = db.execute(
                "SELECT invitation_id, device_id, device_name, device_fingerprint, created_at "
                "FROM invitations WHERE state='PENDING_CONFIRMATION' AND expires_at>? "
                "ORDER BY created_at DESC LIMIT 100", (now,),
            ).fetchall()
        return [{"invitation_id": row[0], "device_id": row[1], "device_name": row[2],
                 "device_fingerprint": row[3], "created_at": _utc(float(row[4]))}
                for row in rows]

    def devices(self) -> list[dict]:
        """Return owner-display fields only; never return keys or credentials."""
        with self._connection() as db:
            rows = db.execute(
                "SELECT device_id, device_name, fingerprint, token_expires_at, revoked_at, created_at "
                "FROM devices ORDER BY created_at DESC LIMIT 100"
            ).fetchall()
            scopes_by_device = {}
            for device_id, scope in db.execute(
                    "SELECT s.device_id, s.scope FROM device_scopes s JOIN devices d USING(device_id) "
                    "WHERE s.revoked_at=0 AND d.revoked_at=0 AND d.token_expires_at>?",
                    (float(self._clock()),)):
                scopes_by_device.setdefault(device_id, []).append(scope)
        return [{
            "device_id": row[0],
            "device_name": row[1],
            "device_fingerprint": row[2],
            "expires_at": _utc(float(row[3])),
            "revoked": bool(float(row[4])),
            "created_at": _utc(float(row[5])),
            "scopes": sorted(scopes_by_device.get(row[0], [])),
        } for row in rows]
