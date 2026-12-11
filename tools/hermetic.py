"""Hermetic test isolation from the owner's live configuration.

Safety tests must exercise the default authorization policy, not whatever the
owner configured on this Mac (e.g. ``full_access``), and must never contact a
running Thozha instance. Import and call ``isolate()`` from ``setUpModule``.
"""
from __future__ import annotations

from unittest.mock import patch

_PATCHERS: list = []


def _default_settings():
    from core import authorization
    return authorization._defaults()


def isolate() -> None:
    """Pin authorization to defaults and clear session grants for this module."""
    if _PATCHERS:
        return
    from core import authorization
    authorization._SESSION_GRANTS.clear()
    p = patch("core.authorization.get_settings", side_effect=_default_settings)
    p.start()
    _PATCHERS.append(p)


def restore() -> None:
    while _PATCHERS:
        _PATCHERS.pop().stop()
