"""Composition root for the USB-loopback Android companion runtime.

Importing this module, constructing no runtime, or calling ``start`` with its
default arguments never creates credentials, task stores, or sockets. The
caller must explicitly enable it from an owner-controlled UI action.
"""
from __future__ import annotations

import ipaddress
from dataclasses import dataclass
from pathlib import Path

from core.companion.http_server import RunningCompanionServer, start_companion_http_server
from core.companion.pairing import PairingAuthority
from core.tasks.companion import CompanionTaskAdapter


@dataclass
class CompanionRuntime:
    authority: PairingAuthority
    task_adapter: CompanionTaskAdapter
    development_adapter: object
    server: RunningCompanionServer

    def create_invitation(self) -> dict[str, str]:
        host, port = self.server.address
        return self.authority.create_invitation(f"http://{host}:{port}")

    def pending_devices(self) -> list[dict]:
        return self.authority.pending_devices()

    def devices(self) -> list[dict]:
        return self.authority.devices()

    def approve(self, invitation_id: str) -> dict:
        return self.authority.approve(invitation_id, approved=True)

    def reject(self, invitation_id: str) -> dict:
        return self.authority.approve(invitation_id, approved=False)

    def revoke_device(self, device_id: str) -> bool:
        revoked = self.authority.revoke(device_id)
        if revoked:
            # A device-wide revoke removes every authority path. Cancel both
            # assistant/research tasks and explicitly granted development jobs.
            # Keep the existing development-job cancellation even if the task
            # engine reports a separate failure; do not silently claim a clean
            # revoke if either worker pool could not be signalled.
            try:
                self.task_adapter.revoke_device_tasks(device_id)
            finally:
                self.development_adapter.revoke_device_jobs(device_id)
        return revoked

    def grant_development(self, device_id: str) -> bool:
        return self.authority.grant_scope(device_id, "development")

    def revoke_development(self, device_id: str) -> bool:
        """Revoke only the elevated scope; assistant/research tasks remain valid."""
        revoked = self.authority.revoke_scope(device_id, "development")
        if revoked:
            self.development_adapter.revoke_device_jobs(device_id)
        return revoked

    def close(self) -> None:
        self.server.close()
        self.development_adapter.shutdown(wait=5.0)

    def __enter__(self):
        return self

    def __exit__(self, *_exc):
        self.close()


def start_companion_runtime(*, enabled: bool = False, data_root: str | Path | None = None,
                            host: str = "127.0.0.1", port: int = 8765,
                            task_engine=None, secret_store=None) -> CompanionRuntime | None:
    """Build the pairing/task services and start the loopback transport.

    ``enabled`` must come from an explicit local owner action. When omitted or
    false, this function returns before touching the key store, task engine,
    filesystem, or network. The private injection parameters exist for
    isolated integration tests; application callers should use the defaults.
    """
    if not enabled:
        return None

    from core.companion.development import CompanionDevelopmentAdapter

    try:
        parsed_host = ipaddress.ip_address(host)
    except ValueError:
        raise ValueError("companion runtime host must be 127.0.0.1") from None
    if parsed_host != ipaddress.ip_address("127.0.0.1"):
        raise ValueError("companion runtime binds only to 127.0.0.1")
    if isinstance(port, bool) or not isinstance(port, int) or not 0 <= port <= 65535:
        raise ValueError("companion runtime port is invalid")

    if data_root is None:
        from core.paths import config_dir, memory_dir
        root = Path(config_dir()) / "companion"
        tasks_root = Path(memory_dir()) / "tasks"
    else:
        root = Path(data_root).expanduser() / "companion"
        tasks_root = Path(data_root).expanduser() / "tasks"

    authority = PairingAuthority(root, secret_store=secret_store)
    if task_engine is None:
        from core.tasks.desktop import ensure
        task_engine = ensure()
    task_adapter = CompanionTaskAdapter(
        task_engine, tasks_root / "companion_requests.sqlite3")
    if data_root is None:
        from actions.dev_agent import PROJECTS_DIR
        projects_root = PROJECTS_DIR
    else:
        projects_root = Path(data_root).expanduser() / "JarvisProjects"
    development_adapter = CompanionDevelopmentAdapter(
        tasks_root / "companion_development.sqlite3",
        projects_root,
        is_still_authorized=lambda device: authority.has_scope(device, "development"),
    )
    from core.companion.conversations import CompanionConversationAdapter
    conversation_adapter = (CompanionConversationAdapter(task_adapter=task_adapter)
                            if data_root is None else None)
    server = start_companion_http_server(
        authority, task_adapter, enabled=True, host=host, port=port,
        development_adapter=development_adapter, conversation_adapter=conversation_adapter)
    if server is None:
        development_adapter.shutdown(wait=1.0)
        raise RuntimeError("the companion server did not start")
    development_adapter.start_scheduler()
    return CompanionRuntime(authority, task_adapter, development_adapter, server)
