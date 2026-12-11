"""Live identity acceptance: send identity questions over a REAL Gemini Live
session configured with the app's own system instruction (JarvisLive._build_config)
and print the answers (from output transcription). Also checks rename + revert.

    QT_QPA_PLATFORM=offscreen .venv/bin/python tools/probe_identity_live.py [--name Friday]
No credentials are printed. The original name is always restored.
"""
import argparse, asyncio, os, sys
from types import SimpleNamespace
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from google import genai
from google.genai import types
from memory.config_manager import load_api_keys, update_config
import main as M

QUESTIONS = ["What is your name?", "Who developed you?", "Which AI models power you?"]


class _Reg(SimpleNamespace):
    def get_tool_declarations(self, *a, **k): return []
    def has(self, n): return False


def build_cfg():
    live = M.JarvisLive.__new__(M.JarvisLive)
    live._plugin_registry = _Reg()
    live._tuned_live = None
    live._enhanced_live = None
    live._resume_handle = None
    live._engine_caps = None
    live.ui = SimpleNamespace(write_log=lambda *a: None, current_file=None, muted=False)
    for attr, val in (("_history_conversation_id", ""), ("_carry_reason", ""),
                      ("_session_handle", None), ("_tool_tier", "core"),
                      ("_action_registry", SimpleNamespace(get_tool_declarations=lambda *a, **k: [],
                                                           has=lambda n: False))):
        setattr(live, attr, val)
    return live._build_config()


async def ask(client, cfg, q):
    got = []
    async with client.aio.live.connect(model=M.LIVE_MODEL if hasattr(M, "LIVE_MODEL") else
                                       "models/gemini-3.1-flash-live-preview", config=cfg) as s:
        await s.send_client_content(turns=types.Content(role="user", parts=[types.Part(text=q)]),
                                    turn_complete=True)
        try:
            async with asyncio.timeout(25):
                async for m in s.receive():
                    sc = m.server_content
                    if sc and sc.output_transcription and sc.output_transcription.text:
                        got.append(sc.output_transcription.text)
                    if sc and sc.turn_complete:
                        break
        except TimeoutError:
            got.append(" <timeout>")
    return "".join(got).strip()


async def run(names):
    client = genai.Client(api_key=load_api_keys().get("gemini_api_key"),
                          http_options={"api_version": "v1beta"})
    original = load_api_keys().get("assistant_name")
    try:
        for n in names:
            if n:
                update_config(assistant_name=n)
            cfg = build_cfg()
            cfg.tools = None   # identity probe only: no tool calls
            from core.identity import assistant_name
            print(f"== configured name: {assistant_name()}")
            for q in QUESTIONS:
                print(f"Q: {q}\nA: {await ask(client, cfg, q)}\n")
    finally:
        update_config(assistant_name=original if original is not None else "Thozha")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", default="Friday")
    a = ap.parse_args()
    asyncio.run(run(["", a.name]))
