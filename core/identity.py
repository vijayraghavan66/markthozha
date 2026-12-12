"""
core/identity.py — the ONE authoritative source of the assistant's identity.

Every component that tells a model (or the user) who the assistant is reads it
from here: the Gemini Live system instruction, background GPT/Codex tasks,
cloud prompts, the edition shim and the UI. Nothing else may carry a default
name — inherited upstream defaults were the source of the assistant
introducing itself under another product name.

Provenance is stated explicitly because without it a Gemini-backed session
answers "who made you?" with "Google". The truthful answer has three layers:
  * the assistant application — built and customised by its owner;
  * the underlying models — Google Gemini (voice), OpenAI GPT/Codex (tasks);
  * upstream code — derived in part from Mark LVIII (non-commercial licence).
"""
from __future__ import annotations

import re

DEFAULT_NAME = "Thozha"
DEFAULT_OWNER = "Vijay Raghavan P"
UPSTREAM = "Mark LVIII"

# Names inherited from the upstream project. A config still carrying one of
# these was never chosen by the owner, so it reads as the default.
_INHERITED = {"jarvis", "j.a.r.v.i.s", "j.a.r.v.i.s."}
_NAME_RE = re.compile(r"^[^\W_][\w .'\-]{0,31}$", re.UNICODE)


def _cfg() -> dict:
    try:
        from memory.config_manager import load_api_keys
        return load_api_keys() or {}
    except Exception:
        return {}


def normalise_name(value: str) -> str:
    """A safe display name, or '' if the value cannot be a name."""
    v = " ".join(str(value or "").split()).strip(" .\"'")
    if not v or not _NAME_RE.match(v):
        return ""
    return v


def assistant_name(cfg: dict | None = None) -> str:
    c = _cfg() if cfg is None else cfg
    name = normalise_name(c.get("assistant_name") or "")
    if not name or name.lower() in _INHERITED:
        return DEFAULT_NAME
    return name


def owner_name(cfg: dict | None = None) -> str:
    c = _cfg() if cfg is None else cfg
    return normalise_name(c.get("owner_name") or "") or DEFAULT_OWNER


def user_name(cfg: dict | None = None) -> str:
    """How to address the user (may be empty: use the respectful form)."""
    c = _cfg() if cfg is None else cfg
    return " ".join(str(c.get("user_name") or "").split())


def snapshot() -> dict:
    c = _cfg()
    return {"assistant_name": assistant_name(c), "owner_name": owner_name(c),
            "user_name": user_name(c)}


def provenance_block(name: str | None = None, owner: str | None = None, *,
                     voice_model: str = "Google Gemini (Live API)",
                     task_model: str = "OpenAI GPT/Codex") -> str:
    """Identity + truthful provenance, for any model's system prompt."""
    n = name or assistant_name()
    o = owner or owner_name()
    return (
        f"[IDENTITY]\n"
        f"Your name is {n}. Always refer to yourself as {n}. You are NOT Jarvis, "
        f"not Gemini, not ChatGPT and not any other assistant; never introduce yourself "
        f"by another name.\n"
        f"Who made you: {n} is a standalone personal assistant developed and maintained "
        f"by {o}. If asked who created or developed you, say {o}.\n"
        f"Underlying models (say this only when asked what powers you): conversation runs "
        f"on {voice_model}; complex background work runs on {task_model}. Google and OpenAI "
        f"built those models, not this assistant — never claim Google or OpenAI developed "
        f"{n}.\n"
        f"Attribution: {n} incorporates some third-party open-source code (notably {UPSTREAM}, "
        f"non-commercial licence), credited in CREDITS.md; mention it truthfully only if asked "
        f"about origins or licensing. Never present yourself as that project.\n"
        f"If your name is changed, use only the new name from then on.\n"
    )


def set_assistant_name(value: str) -> str:
    """Persist a new name. Returns the stored name ('' if rejected).
    'default'/'reset' restores the default."""
    v = str(value or "").strip()
    if v.lower() in ("default", "reset", "original"):
        v = DEFAULT_NAME
    name = normalise_name(v)
    if not name:
        return ""
    from memory.config_manager import update_config
    update_config(assistant_name=name)
    return name
