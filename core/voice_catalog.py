"""Gemini Live prebuilt voice catalogue (authoritative list for Voice Studio).

Names and one-word styles are Google's published prebuilt voices for the
Live / native-audio models. Every name below was verified on 2026-12-11 by
opening a real gemini-3.1-flash-live-preview session with it and receiving
audio (an unknown name is rejected by the server with error 1007).

`register` is how the voice is commonly perceived (Google's own docs group
them this way); it is a description for choosing, not a claim about identity.
No pitch shifting is ever applied: switching voice means a different
prebuilt speaker, applied at session connect.
"""
from __future__ import annotations

# name: (register, style)
VOICES: dict[str, tuple[str, str]] = {
    "Zephyr": ("feminine", "Bright"),
    "Puck": ("masculine", "Upbeat"),
    "Charon": ("masculine", "Informative"),
    "Kore": ("feminine", "Firm"),
    "Fenrir": ("masculine", "Excitable"),
    "Leda": ("feminine", "Youthful"),
    "Orus": ("masculine", "Firm"),
    "Aoede": ("feminine", "Breezy"),
    "Callirrhoe": ("feminine", "Easy-going"),
    "Autonoe": ("feminine", "Bright"),
    "Enceladus": ("masculine", "Breathy"),
    "Iapetus": ("masculine", "Clear"),
    "Umbriel": ("masculine", "Easy-going"),
    "Algieba": ("masculine", "Smooth"),
    "Despina": ("feminine", "Smooth"),
    "Erinome": ("feminine", "Clear"),
    "Algenib": ("masculine", "Gravelly"),
    "Rasalgethi": ("masculine", "Informative"),
    "Laomedeia": ("feminine", "Upbeat"),
    "Achernar": ("feminine", "Soft"),
    "Alnilam": ("masculine", "Firm"),
    "Schedar": ("masculine", "Even"),
    "Gacrux": ("feminine", "Mature"),
    "Pulcherrima": ("feminine", "Forward"),
    "Achird": ("masculine", "Friendly"),
    "Zubenelgenubi": ("masculine", "Casual"),
    "Vindemiatrix": ("feminine", "Gentle"),
    "Sadachbia": ("masculine", "Lively"),
    "Sadaltager": ("masculine", "Knowledgeable"),
    "Sulafat": ("feminine", "Warm"),
}
DEFAULT_VOICE = "Charon"
DEFAULT_FEMININE = "Aoede"
DEFAULT_MASCULINE = "Charon"


def names() -> list[str]:
    return list(VOICES)


def normalise(name: str) -> str:
    n = (name or "").strip().lower()
    for v in VOICES:
        if v.lower() == n:
            return v
    return ""


def by_register(register: str) -> list[str]:
    r = (register or "").strip().lower()
    alias = {"female": "feminine", "woman": "feminine", "girl": "feminine", "lady": "feminine",
             "male": "masculine", "man": "masculine", "boy": "masculine", "guy": "masculine"}
    r = alias.get(r, r)
    return [v for v, (reg, _s) in VOICES.items() if reg == r]


def describe(name: str) -> str:
    v = normalise(name)
    if not v:
        return ""
    reg, style = VOICES[v]
    return f"{v} — {style.lower()}, {reg}"


def pick(*, register: str = "", style: str = "", current: str = "", exclude: tuple = ()) -> str:
    """Choose a voice for a natural request ('a female voice', 'a different
    voice', 'something warmer'). Deterministic: prefers the documented default
    for a register, then a style match, then the next voice after `current`."""
    pool = by_register(register) if register else names()
    pool = [v for v in pool if v not in exclude and v != current] or [v for v in pool if v != current]
    if not pool:
        return ""
    if style:
        s = style.strip().lower()
        for v in pool:
            if VOICES[v][1].lower() == s:
                return v
    if register:
        pref = DEFAULT_FEMININE if by_register(register) and VOICES[pool[0]][0] == "feminine" else DEFAULT_MASCULINE
        if pref in pool:
            return pref
    if current in names():
        order = names()
        i = order.index(current)
        for v in order[i + 1:] + order[:i]:
            if v in pool:
                return v
    return pool[0]
