"""Diagnostic: what does Gemini Live's input transcription return for Tamil /
Tanglish / English audio, with and without language hints?

Audio is synthesized locally with macOS `say` (Vani = ta_IN, Rishi = en_IN),
resampled to the same 16 kHz mono PCM Thozha sends.  Nothing personal is used.
Usage: .venv/bin/python tools/probe_transcription.py
"""
import asyncio, os, subprocess, sys, tempfile, wave
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from google import genai
from google.genai import types
from memory.config_manager import load_api_keys

MODEL = "models/gemini-3.1-flash-live-preview"
SAMPLES = [
    ("tamil", "Vani", "அந்த பாட்டை யூடியூப்ல ப்ளே பண்ணு"),
    ("tanglish", "Vani", "Thozha, அந்த folder open பண்ணு please"),
    ("english", "Rishi", "Open the newclass file folder on my desktop"),
]


def pcm16k(voice, text):
    d = tempfile.mkdtemp()
    aiff, wav = os.path.join(d, "a.aiff"), os.path.join(d, "a.wav")
    subprocess.run(["say", "-v", voice, "-o", aiff, text], check=True)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, wav], check=True)
    with wave.open(wav) as w:
        return w.readframes(w.getnframes())


async def transcribe(client, pcm, tcfg):
    cfg = {"response_modalities": ["AUDIO"], "input_audio_transcription": tcfg}
    got = []
    async with client.aio.live.connect(model=MODEL, config=cfg) as s:
        for i in range(0, len(pcm), 3200):
            await s.send_realtime_input(audio=types.Blob(data=pcm[i:i + 3200], mime_type="audio/pcm;rate=16000"))
            await asyncio.sleep(0.1)
        await s.send_realtime_input(audio=types.Blob(data=b"\0" * 32000, mime_type="audio/pcm;rate=16000"))
        await s.send_realtime_input(audio_stream_end=True)
        try:
            async with asyncio.timeout(12):
                async for m in s.receive():
                    sc = m.server_content
                    if sc and sc.input_transcription and sc.input_transcription.text:
                        got.append(sc.input_transcription.text)
                    if sc and (sc.turn_complete or sc.generation_complete):
                        break
        except TimeoutError:
            pass
    return "".join(got).strip()


async def main():
    client = genai.Client(api_key=load_api_keys().get("gemini_api_key"),
                          http_options={"api_version": "v1beta"})
    configs = {"default {}": {}, "language_codes ta-IN,en-IN": {"language_codes": ["ta-IN", "en-IN"]}}
    for label, voice, text in SAMPLES:
        pcm = pcm16k(voice, text)
        for name, tcfg in configs.items():
            try:
                out = await transcribe(client, pcm, tcfg)
            except Exception as e:
                out = f"ERROR {type(e).__name__}: {str(e)[:160]}"
            print(f"[{label:8}] {name:28} -> {out!r}")


asyncio.run(main())
