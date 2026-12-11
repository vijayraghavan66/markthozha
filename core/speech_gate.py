"""Local speech gate for the Live microphone stream (Thozha 5.4).

Problem it solves: the microphone used to stream *every* block to Gemini Live,
including room noise, keyboard, fans and distant speech.  The server's
recogniser then "transcribed" that noise as Spanish, Korean, Hindi, etc.

The gate tracks an adaptive noise floor and only passes real audio while the
block energy stays clearly above it (with attack, hangover and a short
pre-roll so word onsets are not clipped).  Outside speech it emits *digital
silence* of the same length, so the server-side activity detector still sees a
continuous stream and ends the turn normally — it just never receives noise to
mis-transcribe.

Pure numpy, no I/O; safe to call from the PortAudio callback thread.
"""
from __future__ import annotations

import collections
import math
from dataclasses import dataclass, field

import numpy as np


def block_rms(samples) -> float:
    x = np.asarray(samples, dtype=np.float32).reshape(-1)
    if x.size == 0:
        return 0.0
    return float(math.sqrt(float(np.mean(x * x))))


def block_dbfs(rms: float) -> float:
    return 20.0 * math.log10(max(rms, 1e-9) / 32768.0)


@dataclass
class GateStats:
    blocks: int = 0
    passed: int = 0
    silenced: int = 0
    clipped: int = 0
    noise_floor: float = 0.0
    last_rms: float = 0.0
    onsets: int = 0

    def as_dict(self) -> dict:
        return {
            "blocks": self.blocks, "passed": self.passed, "silenced": self.silenced,
            "clipped_blocks": self.clipped, "onsets": self.onsets,
            "noise_floor_dbfs": round(block_dbfs(self.noise_floor), 1),
            "last_dbfs": round(block_dbfs(self.last_rms), 1),
        }


@dataclass
class SpeechGate:
    """Energy gate with an adaptive noise floor.

    ratio:      block RMS must exceed noise_floor * ratio to count as voiced.
    min_rms:    absolute floor (int16 RMS) — silence in a dead-quiet room.
    attack:     consecutive voiced blocks required to open (cough rejection).
    hangover:   blocks kept open after the last voiced block (word gaps).
    preroll:    blocks buffered before opening so onsets are not clipped.
    """
    ratio: float = 2.0          # ~6 dB above the room (2.8 ≈ 9 dB cut quiet speech)
    min_rms: float = 180.0
    attack: int = 2
    hangover: int = 12          # ~0.77 s at 1024/16 kHz
    preroll: int = 4
    enabled: bool = True
    stats: GateStats = field(default_factory=GateStats)

    def __post_init__(self):
        self._floor = 0.0
        self._run = 0
        self._hold = 0
        self._open = False
        self._pre: collections.deque = collections.deque(maxlen=max(0, self.preroll))
        self._hist: collections.deque = collections.deque(maxlen=80)   # ~5 s

    @property
    def is_open(self) -> bool:
        return self._open

    @property
    def noise_floor(self) -> float:
        return self._floor

    def reset(self) -> None:
        self._run = 0
        self._hold = 0
        self._open = False
        self._pre.clear()

    def _adapt(self, rms: float, voiced: bool) -> None:
        # Minimum statistics: the floor is a LOW percentile of the last ~5 s of
        # block energy, not an average of "unvoiced" blocks. The old average
        # let quiet speech that missed the threshold raise the floor, which
        # then raised the threshold further — speech 5-8 dB above the room was
        # silenced entirely (measured with core.speech_gate.evaluate).
        self._hist.append(rms)
        if self._floor <= 0.0:
            self._floor = rms
            return
        target = float(np.percentile(self._hist, 15)) if len(self._hist) >= 8 else min(self._floor, rms)
        k = 0.3 if target < self._floor else 0.05
        self._floor += k * (target - self._floor)

    def process(self, samples) -> list[bytes]:
        """Feed one int16 block; return the byte chunks to transmit.

        Usually one chunk (real audio or same-length silence).  On opening, the
        pre-roll blocks are flushed first, so several chunks may be returned.
        """
        x = np.asarray(samples, dtype=np.int16).reshape(-1)
        raw = x.tobytes()
        if not self.enabled:
            return [raw]
        rms = block_rms(x)
        st = self.stats
        st.blocks += 1
        st.last_rms = rms
        if x.size and int(np.max(np.abs(x.astype(np.int32)))) >= 32700:
            st.clipped += 1
        threshold = max(self.min_rms, self._floor * self.ratio)
        voiced = rms >= threshold
        self._adapt(rms, voiced)
        st.noise_floor = self._floor

        if voiced:
            self._run += 1
        else:
            self._run = 0

        if self._open:
            if voiced:
                self._hold = self.hangover
            else:
                self._hold -= 1
                if self._hold <= 0:
                    self._open = False
            if self._open:
                st.passed += 1
                return [raw]
        elif self._run >= self.attack:
            self._open = True
            self._hold = self.hangover
            st.onsets += 1
            out = list(self._pre) + [raw]
            self._pre.clear()
            st.passed += len(out)
            return out

        if self._pre.maxlen:
            self._pre.append(raw)
        st.silenced += 1
        return [bytes(len(raw))]


# ── live gate registry (in-app settings / meter) ─────────────────────────────
_LIVE: "SpeechGate | None" = None


def register_live(gate: "SpeechGate") -> None:
    global _LIVE
    _LIVE = gate


def live() -> "SpeechGate | None":
    return _LIVE


def apply_settings(enabled: bool | None = None, ratio: float | None = None,
                   persist: bool = True) -> dict:
    """Change the RUNNING gate immediately and (optionally) persist. Ratio is
    clamped to a sane band so a slider cannot make the gate pass everything
    by accident or silence normal speech."""
    patch = {}
    g = _LIVE
    if ratio is not None:
        ratio = max(1.3, min(6.0, float(ratio)))
        patch["ratio"] = round(ratio, 2)
        if g is not None:
            g.ratio = ratio
    if enabled is not None:
        patch["enabled"] = bool(enabled)
        if g is not None:
            g.enabled = bool(enabled)
            g.reset()
    if persist and patch:
        try:
            from memory.config_manager import load_api_keys, update_config
            cur = dict(load_api_keys().get("speech_gate") or {})
            cur.update(patch)
            update_config(speech_gate=cur)
        except Exception:
            pass
    return patch


def meter() -> dict:
    """Content-free live readings for the settings meter."""
    g = _LIVE
    if g is None:
        return {"available": False}
    d = g.stats.as_dict()
    thr = max(g.min_rms, g.noise_floor * g.ratio)
    d.update(available=True, enabled=g.enabled, open=g.is_open, ratio=round(g.ratio, 2),
             threshold_dbfs=round(block_dbfs(thr), 1))
    return d


def evaluate(samples, gate: "SpeechGate | None" = None, block: int = 1024) -> dict:
    """Before/after comparison on a recording: how much of the signal's energy
    the gate transmitted, and how many *loud* blocks (likely speech, >= 10 dB
    above the measured quiet floor) it silenced. Nothing is stored."""
    x = np.asarray(samples, dtype=np.int16).reshape(-1)
    g = gate or SpeechGate()
    blocks = [x[i:i + block] for i in range(0, len(x) - block + 1, block)]
    if not blocks:
        return {"blocks": 0}
    rms = np.array([block_rms(b) for b in blocks])
    quiet = float(np.percentile(rms, 20)) or 1.0
    loud = rms >= quiet * 10 ** (4 / 20)     # anything clearly above the room
    passed = []
    e_out = 0.0
    for b in blocks:
        chunks = g.process(b)
        # The block itself is the last chunk; earlier chunks are pre-roll
        # (audio of blocks already counted as silenced, now transmitted).
        passed.append(chunks[-1] != bytes(len(chunks[-1])) or not np.any(b))
        for c in chunks:
            e_out += float(np.sum(np.frombuffer(c, dtype=np.int16).astype(np.float64) ** 2))
    passed_mask = np.array(passed)
    e_in = float(np.sum(np.concatenate(blocks).astype(np.float64) ** 2)) or 1.0
    lost_loud = int(np.sum(loud & ~passed_mask))
    return {
        "blocks": len(blocks), "loud_blocks": int(loud.sum()),
        "loud_blocks_silenced": lost_loud,
        "loud_retained_pct": round(100.0 * (1 - lost_loud / max(1, int(loud.sum()))), 1),
        "energy_retained_pct": round(100.0 * e_out / e_in, 1),
        "quiet_floor_dbfs": round(block_dbfs(quiet), 1),
        "speech_dbfs": round(block_dbfs(float(np.percentile(rms, 90))), 1),
        "snr_db": round(block_dbfs(float(np.percentile(rms, 90))) - block_dbfs(quiet), 1),
        "gate": g.stats.as_dict(),
    }


# ── transcript plausibility ──────────────────────────────────────────────────
# Script ranges the user actually speaks (English/Tanglish = Latin, Tamil).
_EXPECTED = {
    "auto": ("latin", "tamil"), "en": ("latin",),
    "ta": ("latin", "tamil"), "ta-en": ("latin", "tamil"),
}
_SPANISH_MARKS = set("¿¡ñÑáéíóúÁÉÍÓÚ")


def _script(ch: str) -> str:
    o = ord(ch)
    if 0x0B80 <= o <= 0x0BFF:
        return "tamil"
    if 0x0900 <= o <= 0x097F:
        return "devanagari"
    if 0xAC00 <= o <= 0xD7AF or 0x1100 <= o <= 0x11FF or 0x3130 <= o <= 0x318F:
        return "hangul"
    if 0x3040 <= o <= 0x30FF or 0x4E00 <= o <= 0x9FFF:
        return "cjk"
    if 0x0600 <= o <= 0x06FF:
        return "arabic"
    if 0x0400 <= o <= 0x04FF:
        return "cyrillic"
    if ch.isalpha():
        return "latin"
    return ""


def transcript_plausible(text: str, language_pref: str = "auto") -> bool:
    """False when a transcript is dominated by a script the user does not speak
    (e.g. Hangul or Devanagari for a Tamil/English speaker) or carries Spanish
    punctuation.  Used to keep noise transcripts from titling conversations and
    to flag likely mis-recognition in diagnostics — never to silently drop what
    the user said to the model."""
    t = str(text or "").strip()
    if not t:
        return False
    if any(c in _SPANISH_MARKS for c in t):
        return False
    counts: dict[str, int] = {}
    for ch in t:
        s = _script(ch)
        if s:
            counts[s] = counts.get(s, 0) + 1
    total = sum(counts.values())
    if not total:
        return False
    ok = sum(counts.get(s, 0) for s in _EXPECTED.get(language_pref, _EXPECTED["auto"]))
    return ok / total >= 0.6
