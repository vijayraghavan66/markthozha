"""Gemini Live native-audio conversation (google-genai SDK, Apache-2.0).

Mic (sounddevice, 16 kHz mono int16) → Live session → native 24 kHz PCM → speaker.
Computer objectives, screen questions and background work are exposed to the
model as tools so ordinary conversation never waits for Codex. Levels are
published for the Swift island; no raw audio is stored.
"""
from __future__ import annotations

import asyncio
import json
import queue
import threading
import time

import numpy as np
import sounddevice as sd
from google import genai
from google.genai import types

DEFAULT_MODEL = "gemini-2.5-flash-native-audio-preview-09-2025"

TOOLS = [types.Tool(function_declarations=[
    types.FunctionDeclaration(
        name="computer_task",
        description="Operate an app or the browser on the user's Mac to achieve an objective (open, click, type, calculate, save, navigate). Use for any request to DO something on the computer, including follow-ups like 'do that again' or 'now save it'.",
        parameters=types.Schema(type="OBJECT", properties={
            "objective": types.Schema(type="STRING", description="The full objective in English."),
            "app": types.Schema(type="STRING", description="Target app name if known, else empty."),
        }, required=["objective"])),
    types.FunctionDeclaration(
        name="screen_status",
        description="Report exactly what Thozha can currently observe on the user's screen and which permissions are granted. Call this when asked 'can you see my screen' or similar.",
        parameters=types.Schema(type="OBJECT", properties={})),
    types.FunctionDeclaration(
        name="look_at_screen",
        description="Take one authorized screenshot and answer a question about what is visible.",
        parameters=types.Schema(type="OBJECT", properties={"question": types.Schema(type="STRING")}, required=["question"])),
    types.FunctionDeclaration(
        name="background_task",
        description="Start long-running work (research, writing, coding) in the background. Returns immediately; the result is announced later.",
        parameters=types.Schema(type="OBJECT", properties={"objective": types.Schema(type="STRING")}, required=["objective"])),
])]


class VoiceSession:
    def __init__(self, api_key: str, tools_handler, emit, name="Thozha", voice="Puck", model=DEFAULT_MODEL, instructions=""):
        self.client = genai.Client(api_key=api_key)
        self.tools_handler, self.emit = tools_handler, emit
        self.name, self.voice, self.model, self.instructions = name, voice, model, instructions
        self.loop: asyncio.AbstractEventLoop | None = None
        self.session = None
        self.stop_evt = threading.Event()
        self.mic_q: asyncio.Queue | None = None
        self.play_q: "queue.Queue[bytes|None]" = queue.Queue()
        self.stats = {"mic_chunks": 0, "sent": 0, "dropped": 0, "audio_in": 0, "played": 0, "turns": 0}
        self.speaking_until = 0.0
        self.first_audio_at = None
        self.user_spoke_at = None
        self.latencies: list[float] = []
        self.pending_notes: list[str] = []

    def config(self):
        sys = (f"You are {self.name}, the user's personal Mac assistant. Speak naturally and briefly. Default to English; "
               "reply in Tamil or Tanglish when the user speaks it. For any request to act on the computer call computer_task "
               "and only claim success when the tool result says verified. When asked whether you can see the screen, call "
               "screen_status and answer from it truthfully. Use background_task for long work and keep talking meanwhile.\n"
               + self.instructions)
        return types.LiveConnectConfig(
            response_modalities=["AUDIO"],
            system_instruction=sys,
            tools=TOOLS,
            speech_config=types.SpeechConfig(voice_config=types.VoiceConfig(prebuilt_voice_config=types.PrebuiltVoiceConfig(voice_name=self.voice))),
            input_audio_transcription=types.AudioTranscriptionConfig(),
            output_audio_transcription=types.AudioTranscriptionConfig(),
            session_resumption=types.SessionResumptionConfig(),
        )

    # ── public ──────────────────────────────────────────────────────────────
    def start(self):
        threading.Thread(target=lambda: asyncio.run(self._main()), daemon=True, name="gemini-live").start()

    def stop(self):
        self.stop_evt.set()
        self.play_q.put(None)

    def send_text(self, text: str):
        if self.loop and self.session:
            asyncio.run_coroutine_threadsafe(self.session.send_client_content(
                turns=types.Content(role="user", parts=[types.Part(text=text)]), turn_complete=True), self.loop)

    def notify(self, text: str):
        """Background result: delivered at the next quiet moment, never mid-sentence."""
        self.pending_notes.append(text)

    # ── internals ───────────────────────────────────────────────────────────
    async def _main(self):
        self.loop = asyncio.get_running_loop()
        self.mic_q = asyncio.Queue(maxsize=50)  # ~5 s of 100 ms chunks; oldest dropped beyond that
        handle = None
        out = threading.Thread(target=self._player, daemon=True); out.start()
        stream = sd.InputStream(samplerate=16000, channels=1, dtype="int16", blocksize=1600, callback=self._mic_cb)
        stream.start()
        self.emit({"type": "voice_state", "state": "connecting"})
        try:
            while not self.stop_evt.is_set():
                cfg = self.config()
                if handle:
                    cfg.session_resumption = types.SessionResumptionConfig(handle=handle)
                try:
                    async with self.client.aio.live.connect(model=self.model, config=cfg) as session:
                        self.session = session
                        self.emit({"type": "voice_state", "state": "listening", "model": self.model, "voice": self.voice})
                        sender = asyncio.create_task(self._sender(session))
                        notes = asyncio.create_task(self._notes(session))
                        try:
                            async for msg in session.receive():
                                if getattr(msg, "session_resumption_update", None) and msg.session_resumption_update.new_handle:
                                    handle = msg.session_resumption_update.new_handle
                                await self._on_message(session, msg)
                                if self.stop_evt.is_set():
                                    break
                        finally:
                            sender.cancel(); notes.cancel()
                except Exception as e:  # network / provider failure → visible state, bounded reconnect
                    self.emit({"type": "voice_state", "state": "reconnecting", "error": str(e)[:200]})
                    await asyncio.sleep(1.5)
        finally:
            stream.stop(); stream.close()
            self.emit({"type": "voice_state", "state": "off"})

    def _mic_cb(self, data, frames, t, status):
        pcm = bytes(data)
        lvl = float(np.sqrt(np.mean(np.square(data.astype(np.float32) / 32768.0))))
        self.stats["mic_chunks"] += 1
        self.emit({"type": "level", "mic": round(min(1.0, lvl * 6), 3)})
        if self.loop and self.mic_q is not None:
            def put():
                if self.mic_q.full():
                    self.mic_q.get_nowait(); self.stats["dropped"] += 1
                self.mic_q.put_nowait(pcm)
            self.loop.call_soon_threadsafe(put)

    async def _sender(self, session):
        while True:
            pcm = await self.mic_q.get()
            await session.send_realtime_input(audio=types.Blob(data=pcm, mime_type="audio/pcm;rate=16000"))
            self.stats["sent"] += 1

    async def _notes(self, session):
        while True:
            await asyncio.sleep(0.5)
            if self.pending_notes and time.monotonic() > self.speaking_until + 1.2:
                note = self.pending_notes.pop(0)
                await session.send_client_content(turns=types.Content(role="user", parts=[types.Part(
                    text=f"[System notice, not from the user] A background task finished. Tell the user briefly and naturally: {note}")]),
                    turn_complete=True)

    async def _on_message(self, session, msg):
        sc = msg.server_content
        if sc:
            if sc.input_transcription and sc.input_transcription.text:
                self.user_spoke_at = self.user_spoke_at or time.monotonic()
                self.emit({"type": "transcript", "role": "user", "text": sc.input_transcription.text})
            if sc.output_transcription and sc.output_transcription.text:
                self.emit({"type": "transcript", "role": "assistant", "text": sc.output_transcription.text})
            if sc.interrupted:
                self._flush_playback()
                self.emit({"type": "interrupted"})
            if sc.model_turn:
                for p in sc.model_turn.parts:
                    if p.inline_data and p.inline_data.data:
                        if self.user_spoke_at:
                            self.latencies.append(time.monotonic() - self.user_spoke_at); self.user_spoke_at = None
                        self.stats["audio_in"] += 1
                        self.play_q.put(p.inline_data.data)
            if sc.turn_complete:
                self.stats["turns"] += 1
                self.emit({"type": "turn_complete", "stats": dict(self.stats)})
        if msg.tool_call:
            responses = []
            for fc in msg.tool_call.function_calls:
                self.emit({"type": "tool_call", "name": fc.name, "args": dict(fc.args or {})})
                result = await asyncio.to_thread(self.tools_handler, fc.name, dict(fc.args or {}))
                responses.append(types.FunctionResponse(id=fc.id, name=fc.name, response={"result": result}))
            await session.send_tool_response(function_responses=responses)

    def _flush_playback(self):
        try:
            while True:
                self.play_q.get_nowait()
        except queue.Empty:
            pass
        self._abort_playback = True

    def _player(self):
        self._abort_playback = False
        with sd.RawOutputStream(samplerate=24000, channels=1, dtype="int16", blocksize=0) as out:
            while not self.stop_evt.is_set():
                chunk = self.play_q.get()
                if chunk is None:
                    break
                self._abort_playback = False
                arr = np.frombuffer(chunk, dtype=np.int16)
                self.emit({"type": "level", "out": round(min(1.0, float(np.sqrt(np.mean((arr / 32768.0) ** 2))) * 5), 3)})
                self.speaking_until = time.monotonic() + len(arr) / 24000
                if not self._abort_playback:
                    out.write(chunk)
                    self.stats["played"] += 1
