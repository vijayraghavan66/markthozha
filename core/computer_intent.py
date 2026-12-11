"""Narrow deterministic routes for obvious one-step desktop requests."""
from __future__ import annotations

import re


_OPEN_APP = re.compile(
    r"^(?:please\s+)?(?:open|launch|start)\s+(?:the\s+)?"
    r"([\w][\w .&+'()\-]{0,59})[.!?]*$",
    re.IGNORECASE,
)
_COMPOUND = re.compile(r"\b(?:and|then|after|before|with|to)\b|[/\\:]", re.IGNORECASE)
_TEXT_IN_APP = re.compile(
    r"^(?:please\s+)?(?:type|write|enter|insert)\b.*?\b(?:in|into)\s+"
    r"([A-Za-z][A-Za-z0-9 .+\-]{0,39}?)(?=\s*:\s*|\s+(?:and|with|saying|that)\b|$)"
    r"(?:\s*:\s*.*)?$",
    re.IGNORECASE,
)


def simple_app_launch(task: str) -> str | None:
    """Return a plain application name only for an unambiguous one-step launch.

    Multi-step requests and URLs deliberately remain on their normal tool path.
    The returned string is still passed through the regular open_app registry,
    including its authorization and launch verification.
    """
    match = _OPEN_APP.fullmatch(" ".join(str(task or "").split()))
    if not match:
        return None
    name = match.group(1).strip().rstrip(".!?")
    if not name or len(name) > 60 or _COMPOUND.search(name):
        return None
    return name


def explicit_text_target(task: str) -> str | None:
    """Resolve an app explicitly named in a simple type/write request."""
    match = _TEXT_IN_APP.fullmatch(" ".join(str(task or "").split()))
    if not match:
        return None
    name = match.group(1).strip()
    if not name or _COMPOUND.search(name):
        return None
    return name


def is_local_brightness_lookup(task: str) -> bool:
    """Recognize a settings-location question that needs no image sharing."""
    text = " ".join(str(task or "").casefold().split())
    if "brightness" not in text or "system settings" not in text:
        return False
    return any(word in text for word in ("locate", "find", "where", "show", "open"))
