"""Measure the real microphone path Thozha uses (no network, no recording kept).

    .venv/bin/python tools/audio_diagnostics.py [--seconds 8] [--device NAME]

Reports device, native rate, noise floor, speech level, clipping, and what the
speech gate would pass vs. silence. Stay quiet for the first 3 s, then speak.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import numpy as np
import sounddevice as sd

from core.speech_gate import SpeechGate, block_dbfs, block_rms

RATE, BLOCK = 16000, 1024


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seconds", type=float, default=8.0)
    ap.add_argument("--device", default=None)
    a = ap.parse_args()
    info = sd.query_devices(a.device, kind="input")
    gate = SpeechGate()
    levels: list[float] = []
    n = int(a.seconds * RATE / BLOCK)
    with sd.InputStream(samplerate=RATE, channels=1, dtype="int16",
                        blocksize=BLOCK, device=a.device) as s:
        for _ in range(n):
            blk, overflow = s.read(BLOCK)
            levels.append(block_rms(blk))
            gate.process(blk)
    warm = int(0.5 * RATE / BLOCK)          # CoreAudio start-up transient
    levels = levels[warm:]
    quiet = levels[: max(1, int(2.5 * RATE / BLOCK))]
    report = {
        "device": info["name"], "native_rate": info["default_samplerate"],
        "capture_rate": RATE, "channels": 1,
        "quiet_p50_dbfs": round(block_dbfs(float(np.median(quiet))), 1),
        "speech_p95_dbfs": round(block_dbfs(float(np.percentile(levels, 95))), 1),
        **gate.stats.as_dict(),
    }
    snr = report["speech_p95_dbfs"] - report["quiet_p50_dbfs"]
    report["snr_db"] = round(snr, 1)
    report["verdict"] = ("ok" if snr >= 15 else
                         "low SNR: move closer / reduce noise / pick another mic")
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
