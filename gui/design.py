"""Thozha design system — one source of tokens for the island, the workspace,
settings surfaces and Thozha Pointer.

Direction ("quiet instrument"): neutral graphite/paper surfaces, one warm
accent (Thozha amber) used only for *live* things (voice, running work, focus),
SF Pro typography with a tight scale, 4-pt spacing grid, continuous corners.
No neon, no outlines-as-decoration, no gradients except material depth.
"""
from __future__ import annotations

from dataclasses import dataclass

from PyQt6.QtGui import QColor, QFont, QGuiApplication

# ── spacing / geometry (4-pt grid) ─────────────────────────────────────────
S1, S2, S3, S4, S5, S6, S8 = 4, 8, 12, 16, 20, 24, 32
R_SM, R_MD, R_LG, R_XL = 8, 12, 16, 22          # control, field, card, surface

# ── motion (spring parameters shared by island + workspace) ────────────────
SPRING_SHAPE = (300.0, 0.86)       # stiffness, damping ratio — expansion
SPRING_SHAPE_CLOSE = (420.0, 1.0)  # retraction: critically damped, no bounce
SPRING_CONTENT = (520.0, 1.0)
CONTENT_REVEAL_AT = 0.55           # fraction of open height before content fades in

ACCENT_HEX = "#FFB340"


@dataclass(frozen=True)
class Palette:
    name: str
    bg: str           # window ground
    sidebar: str      # navigation material
    surface: str      # cards / bubbles
    surface_hi: str   # hover / selected
    field: str        # inputs
    hair: str         # 1px separators
    text: str
    text2: str
    text3: str
    accent: str
    accent_text: str  # text on accent
    ok: str
    err: str
    user_bubble: str
    user_text: str


DARK = Palette(
    "dark", bg="#141416", sidebar="#1B1B1E", surface="#202024", surface_hi="#2A2A2F",
    field="#1E1E22", hair="#2C2C31", text="#F2F2F4", text2="#A1A1A8", text3="#6B6B73",
    accent=ACCENT_HEX, accent_text="#1A1206", ok="#62D68C", err="#FF6961",
    user_bubble="#2E2A24", user_text="#F6EBDA")

LIGHT = Palette(
    "light", bg="#FAFAF9", sidebar="#F1F1EF", surface="#FFFFFF", surface_hi="#EBEBE8",
    field="#FFFFFF", hair="#E2E2DF", text="#1C1C1E", text2="#5E5E63", text3="#9A9A9F",
    accent="#E8940F", accent_text="#FFFFFF", ok="#2F9E5B", err="#D93A32",
    user_bubble="#F4EBDD", user_text="#2A2015")


def system_is_dark() -> bool:
    try:
        from PyQt6.QtCore import Qt
        hints = QGuiApplication.styleHints()
        return hints.colorScheme() != Qt.ColorScheme.Light
    except Exception:
        return True


def palette(pref: str = "system") -> Palette:
    pref = (pref or "system").lower()
    if pref == "light":
        return LIGHT
    if pref == "dark":
        return DARK
    return DARK if system_is_dark() else LIGHT


def qc(hex_: str, alpha: float | None = None) -> QColor:
    c = QColor(hex_)
    if alpha is not None:
        c.setAlphaF(alpha)
    return c


# ── typography (SF Pro via the system UI font) ─────────────────────────────
TYPE = {                      # size, weight, tracking(px)
    "display": (22, QFont.Weight.DemiBold, -0.4),
    "title": (15, QFont.Weight.DemiBold, -0.2),
    "body": (13.5, QFont.Weight.Normal, 0.0),
    "body_m": (13.5, QFont.Weight.Medium, 0.0),
    "small": (12, QFont.Weight.Normal, 0.0),
    "caption": (11, QFont.Weight.Medium, 0.2),
    "eyebrow": (10.5, QFont.Weight.DemiBold, 0.6),
}


def font(role: str = "body") -> QFont:
    size, weight, track = TYPE.get(role, TYPE["body"])
    f = QFont(".AppleSystemUIFont")
    f.setPointSizeF(size)
    f.setWeight(weight)
    if track:
        f.setLetterSpacing(QFont.SpacingType.AbsoluteSpacing, track)
    return f


def mono(size: float = 12.0) -> QFont:
    f = QFont("SF Mono")
    f.setStyleHint(QFont.StyleHint.Monospace)
    f.setPointSizeF(size)
    return f
