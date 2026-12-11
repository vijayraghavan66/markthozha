"""Local-only heuristics that keep secrets out of clipboard suggestions."""
from __future__ import annotations

import re

_PATTERNS = [
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    re.compile(r"\b(sk|pk|rk)-[A-Za-z0-9_\-]{16,}"),          # OpenAI/Stripe-style keys
    re.compile(r"\bAIza[0-9A-Za-z_\-]{30,}"),                   # Google API keys
    re.compile(r"\bgh[pousr]_[A-Za-z0-9]{30,}"),               # GitHub tokens
    re.compile(r"\bxox[abprs]-[A-Za-z0-9\-]{10,}"),             # Slack tokens
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),                        # AWS access keys
    re.compile(r"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\."),  # JWTs
    re.compile(r"\b(?:\d[ -]?){13,19}\b"),                      # card-like numbers
    re.compile(r"(?i)\b(password|passwd|secret|api[_-]?key|token|otp)\s*[:=]"),
    re.compile(r"(?i)\b(confidential|internal only|do not distribute)\b"),
]


def is_sensitive(text: str) -> bool:
    """True when the copied text looks like a credential or confidential
    material.  Such text is never shown as a suggestion or sent anywhere."""
    if not text:
        return False
    sample = text[:4000]
    if any(p.search(sample) for p in _PATTERNS):
        return True
    # A single long high-entropy token (no spaces) is almost always a secret.
    tok = sample.strip()
    if " " not in tok and len(tok) >= 32 and re.fullmatch(r"[A-Za-z0-9+/=_\-\.]+", tok):
        classes = sum(bool(re.search(c, tok)) for c in (r"[a-z]", r"[A-Z]", r"\d"))
        return classes >= 3
    return False
