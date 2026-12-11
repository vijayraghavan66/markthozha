"""thozha_self — Thozha's trusted view of, and typed control over, ITSELF.

Answers "which voice / model / agents / permissions" from authoritative local
state, and changes Thozha's own settings (voice, speed, language, mute,
appearance, clipboard suggestions). Never touches macOS System Settings and
never returns keys, tokens or other secret configuration values.
"""
from __future__ import annotations

import subprocess

from core import outcome

APP_VERSION = "5.0-dev"


def _git_rev() -> str:
    try:
        from core.paths import base_dir
        root = str(base_dir())
    except Exception:
        import os
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    try:
        return subprocess.run(["git", "-C", root, "rev-parse", "--short", "HEAD"],
                              capture_output=True, text=True, timeout=2).stdout.strip()
    except Exception:
        return ""


def _agents() -> list[dict]:
    try:
        from core.tasks import desktop as td
        eng = td.engine()
        if eng is None:
            return []
        rows = []
        for t in eng.list(limit=40):
            st = str(t.get("status") or "")
            if st in ("done", "failed", "cancelled"):
                continue
            rows.append({"id": t.get("id"), "title": str(t.get("title") or t.get("goal") or "")[:80],
                         "status": st, "stage": str(t.get("stage") or "")[:60],
                         "agent": str(t.get("agent") or t.get("role") or "")[:30],
                         "parent": t.get("parent") or ""})
        return rows
    except Exception:
        return []


def _status() -> str:
    from memory import config_manager as cm
    from core import voice_catalog as vc
    cfg = cm.load_api_keys()
    facts = {}
    try:
        import main as _m
        facts["conversation_model"] = getattr(_m, "LIVE_MODEL", "").replace("models/", "")
    except Exception:
        pass
    facts["conversation_provider"] = "Gemini Live"
    facts["complex_work_provider"] = "GPT via Codex CLI"
    facts["voice"] = vc.describe(cm.get_voice())
    facts["previous_voice"] = cm.get_previous_voice() or None
    facts["language"] = cm.get_language_pref()
    facts["speaking_pace"] = cfg.get("speaking_pace", "normal")
    facts["appearance"] = cfg.get("ui_appearance", "system")
    facts["clipboard_suggestions"] = bool(cfg.get("clipboard_suggestions", False))
    try:
        from core import authorization
        facts["authorization_mode"] = authorization.get_settings().get("mode")
    except Exception:
        pass
    try:
        import ApplicationServices as AS
        facts["accessibility"] = bool(AS.AXIsProcessTrusted())
    except Exception:
        facts["accessibility"] = "unknown"
    try:
        import Quartz
        facts["screen_capture"] = bool(Quartz.CGPreflightScreenCaptureAccess())
    except Exception:
        facts["screen_capture"] = "unknown"
    agents = _agents()
    running = [a for a in agents if a["status"] == "running"]
    facts["agents_running"] = len(running)
    facts["agents_waiting_or_queued"] = len(agents) - len(running)
    facts["version"] = APP_VERSION + (f" ({_git_rev()})" if _git_rev() else "")
    return outcome.done("thozha_self", **{k: v for k, v in facts.items() if v is not None},
                        tasks="; ".join(f"{a['title']} [{a['status']}{' · ' + a['stage'] if a['stage'] else ''}]"
                                        for a in agents[:8]) or "none")


def _voices() -> str:
    from core import voice_catalog as vc
    from memory import config_manager as cm
    cur = cm.get_voice()
    fem = ", ".join(f"{v} ({vc.VOICES[v][1].lower()})" for v in vc.by_register("feminine"))
    mas = ", ".join(f"{v} ({vc.VOICES[v][1].lower()})" for v in vc.by_register("masculine"))
    return outcome.done("thozha_self", current=cur, feminine=fem, masculine=mas,
                        note="Gemini prebuilt voices; no pitch effects.")


def _request_reconnect(player, reason: str) -> bool:
    cb = getattr(player, "on_voice_change", None) if player is not None else None
    if callable(cb):
        try:
            cb()
            return True
        except Exception:
            return False
    return False


def thozha_self(parameters: dict, player=None) -> str:
    p = dict(parameters or {})
    op = str(p.get("operation") or "status").strip().lower()
    value = " ".join(str(p.get("value") or "").split())[:60]
    from memory import config_manager as cm
    from core import voice_catalog as vc

    if op in ("status", "describe", "what"):
        return _status()
    if op in ("identity", "who", "whoami"):
        from core import identity as ident
        snap = ident.snapshot()
        return outcome.done("thozha_self", name=snap["assistant_name"],
                            developed_by=snap["owner_name"],
                            conversation_model="Google Gemini Live",
                            background_model="OpenAI GPT/Codex",
                            upstream=f"derived in part from {ident.UPSTREAM} (non-commercial licence)")
    if op == "set_name":
        from core import identity as ident
        old = ident.assistant_name()
        new = ident.set_assistant_name(value)
        if not new:
            return outcome.ask("thozha_self", "What name should I use? (letters, up to 32 characters)")
        if new == old:
            return outcome.done("thozha_self", name=new, changed=False)
        applied = False
        cb = getattr(player, "apply_identity", None) if player is not None else None
        if callable(cb):
            try:
                cb(new)
                applied = True
            except Exception:
                applied = False
        return outcome.done("thozha_self", name=new, previous=old, changed=True,
                            applies=("now: UI updated; voice session reconnects after this reply "
                                     "with the conversation kept; all chats and background "
                                     "agents use it") if applied else "on the next connection")
    if op in ("list_voices", "voices"):
        return _voices()
    if op in ("agents", "tasks", "activity"):
        agents = _agents()
        if not agents:
            return outcome.done("thozha_self", agents_running=0, detail="No background tasks are active.")
        return outcome.done("thozha_self",
                            agents_running=sum(a["status"] == "running" for a in agents),
                            tasks="; ".join(f"{a['title']} [{a['status']}"
                                            f"{' · ' + a['stage'] if a['stage'] else ''}]" for a in agents))
    if op == "set_voice":
        cur = cm.get_voice()
        v = value.lower()
        if v in ("previous", "last", "old", "before"):
            new = cm.get_previous_voice()
            if not new:
                return outcome.failed("thozha_self", "there is no previous voice recorded yet")
        elif v in ("different", "another", "next", "other", "random"):
            new = vc.pick(register=vc.VOICES.get(cur, ("", ""))[0], current=cur)
        elif v in ("default", "reset"):
            new = vc.DEFAULT_VOICE
        else:
            new = vc.normalise(value)
            if not new:
                reg = ("feminine" if any(w in v for w in ("female", "femin", "woman", "girl", "lady"))
                       else "masculine" if any(w in v for w in ("male", "mascul", "man", "boy", "guy"))
                       else "")
                style = next((s for s in ("warm", "soft", "bright", "firm", "gentle", "smooth", "clear",
                                          "upbeat", "mature", "casual", "friendly") if s in v), "")
                new = vc.pick(register=reg, style=style, current=cur) if (reg or style) else ""
        if not new:
            return outcome.ask("thozha_self", f"I don't have a voice called '{value}'. "
                               "Ask for feminine, masculine, a style, or a name from list_voices.")
        if new == cur:
            return outcome.done("thozha_self", voice=vc.describe(new), changed=False)
        cm.save_voice(new)
        applied = _request_reconnect(player, "new voice")
        return outcome.done("thozha_self", voice=vc.describe(new), previous=cur, changed=True,
                            applies=("after this reply: the voice session reconnects (background "
                                     "tasks keep running)") if applied else "on the next connection")
    if op == "set_pace":
        pace = {"slower": "slow", "slow": "slow", "faster": "fast", "fast": "fast",
                "normal": "normal", "default": "normal"}.get(value.lower().split(" ")[-1] if value else "", "")
        if not pace:
            return outcome.ask("thozha_self", "Slower, normal or faster?")
        cm.update_config(speaking_pace=pace)
        applied = _request_reconnect(player, "new voice")
        return outcome.done("thozha_self", speaking_pace=pace,
                            note="Gemini Live has no speed parameter; applied as a speaking-style "
                                 "instruction" + (" after a short reconnect at the end of this reply."
                                                  if applied else " on the next connection."))
    if op == "set_language":
        m = {"auto": "auto", "automatic": "auto", "english": "en", "en": "en", "tamil": "ta",
             "ta": "ta", "tanglish": "ta-en", "tamil and english": "ta-en", "ta-en": "ta-en",
             "both": "ta-en", "mixed": "ta-en"}.get(value.lower(), "")
        if not m:
            return outcome.ask("thozha_self", "Automatic, English, Tamil, or Tamil and English?")
        cm.save_language_pref(m)
        applied = _request_reconnect(player, "language")
        return outcome.done("thozha_self", language=m, applies="after reconnect" if applied else "next connection")
    if op in ("mute", "unmute"):
        want = op == "mute"
        if player is None or not hasattr(player, "muted"):
            return outcome.failed("thozha_self", "the microphone control is unavailable")
        try:
            player.muted = want
        except Exception as exc:
            return outcome.failed("thozha_self", f"could not change mute ({type(exc).__name__})")
        return outcome.done("thozha_self", muted=bool(player.muted))
    if op == "set_appearance":
        a = value.lower().replace(" mode", "").strip()
        if a not in ("system", "light", "dark"):
            return outcome.ask("thozha_self", "System, light or dark?")
        cm.update_config(ui_appearance=a)
        cb = getattr(player, "apply_appearance", None) if player is not None else None
        if callable(cb):
            cb(a)
        return outcome.done("thozha_self", appearance=a)
    if op == "set_clipboard_suggestions":
        on = value.lower() in ("on", "true", "yes", "enable", "enabled")
        cm.update_config(clipboard_suggestions=on)
        return outcome.done("thozha_self", clipboard_suggestions=on, applies="after restart" if on else "now")
    return outcome.failed("thozha_self", f"unknown operation '{op}'")


TOOL = {
    "name": "thozha_self",
    "tier": "core",
    "description": (
        "Thozha's own state and settings. Use for ANY question or change about the assistant "
        "itself: 'which voice/model are you using', 'switch to a female/male voice', 'try a "
        "different voice', 'use your previous voice', 'speak slower', 'reply in Tamil/Tanglish', "
        "'mute yourself', 'dark mode', 'turn off clipboard suggestions', 'what agents are running', "
        "'what are you doing right now', 'is accessibility/screen capture allowed', 'what version'. "
        "Your voice is a Gemini prebuilt voice — NEVER change macOS Spoken Content for it. "
        "'Change your name to X' / 'call yourself X' / 'go back to your original name' → "
        "set_name (value: the new name, or 'default'). 'Who are you / who made you / what model "
        "are you' → identity. "
        "operation: status | identity | set_name | list_voices | agents | set_voice (value: feminine, masculine, a "
        "voice name, a style like 'warm', 'different', 'previous', 'default') | set_pace "
        "(slower/normal/faster) | set_language (auto/english/tamil/tanglish) | mute | unmute | "
        "set_appearance (system/light/dark) | set_clipboard_suggestions (on/off). Report the "
        "returned facts only."
    ),
    "brief": "Assistant's own name/identity/status/voice/language/mute/appearance/agents. Never macOS settings.",
    "parameters": {
        "type": "OBJECT",
        "properties": {
            "operation": {"type": "STRING", "enum": [
                "status", "identity", "set_name", "list_voices", "agents", "set_voice", "set_pace", "set_language",
                "mute", "unmute", "set_appearance", "set_clipboard_suggestions"]},
            "value": {"type": "STRING", "description": "Value for set_* operations."},
        },
        "required": ["operation"],
    },
    "handler": thozha_self,
}
