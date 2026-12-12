# Thozha

**A personal AI assistant for macOS that listens, understands and gets work done on your computer.**

*Thozha* (தோழா) means "friend" in Tamil. It runs as a native Mac app that sits in your MacBook's notch. You can talk to it naturally in English, Tamil or Tanglish. It handles bigger jobs with background agents while you keep talking, and it operates your apps with checks that the job was actually done.

Thozha is developed and maintained by **Vijay Raghavan P**.

---

## Vision

One assistant that remembers you, follows your instructions and keeps working while you talk to it. It should be honest about what it has and hasn't done.

The architecture follows three rules:

- **Gemini Live for conversation**: low-latency, natural, multilingual voice.
- **GPT / Codex for complex work**: research, development and multi-step reasoning, run as background agents.
- **Native tools for deterministic operations**: macOS APIs, Accessibility and app menus, rather than expensive reasoning for simple actions.

## Current capabilities (v5.5.x)

| Area | What works today |
|---|---|
| Native macOS app | Signed `Thozha.app` with a stable bundle ID, so privacy permissions stay granted across updates |
| Dynamic Island | A notch-sized black island with a rim glow that reacts to your voice and Thozha's, plus a hover-expanded Mini Thozha |
| Voice | Real-time Gemini Live conversation, a speech gate that filters background noise, configurable voices, Tamil, English and Tanglish |
| Conversations | Multiple saved chats you can switch, rename, archive, restore and search, with safe bulk cleanup |
| Universal memory | Memories, preferences and reviewed instructions shared across all chats, with version history and conflict resolution |
| Multi-agent execution | Background tasks with researcher, coder and verifier child agents, each owned by the chat that started it |
| Computer intelligence | Objective-oriented desktop agent: observe, plan, act, verify, replan, using app menus and Accessibility |
| Thozha Pointer | A ghost cursor that points at and highlights controls to guide or show what Thozha is doing |
| Identity | Configurable assistant name ("change your name to …"), applied the same way by every provider and agent |

## Native macOS experience

Thozha is a real application in `~/Applications`, not a terminal script. It launches from Spotlight or the Dock, keeps one running instance, and shuts down cleanly. The main workspace provides chats, Activity, memory, settings and Voice Studio.

## Dynamic Island

- **Idle:** matches the physical notch exactly, pure black, with no labels.
- **Voice:** a soft rim glow in Pearl by default. Its intensity, spread, softness and colour are configurable, and it responds to your microphone and Thozha's actual speech.
- **Activity:** expands horizontally only. A small thinking indicator, or one animated agent icon while real background work is running.
- **Mini Thozha:** opens vertically only on hover or click. Chat, conversation switcher, Activity, tasks, individual agents, events, results and approvals are all handled in the island without opening the workspace.

## Real-time voice conversation

- Streams over Gemini Live with interruption, reconnection and session resumption. Reconnecting keeps the current conversation.
- The speech gate tracks your room's noise floor and only sends real speech, which cuts down on wrong-language transcriptions caused by noise.
- **Settings → Microphone** has a live level meter, sensitivity control and gate on/off switch. `tools/audio_diagnostics.py` measures your microphone's signal-to-noise.
- Voice Studio offers provider voices, masculine and feminine options, and previews.

## Computer intelligence

Thozha works towards a goal rather than replaying fixed clicks:

1. **Observe** the frontmost app, its window, controls and menu bar through Accessibility.
2. **Plan** with GPT, up to six predictable steps at a time, plus the evidence that should appear when the goal is met.
3. **Act** using menu commands and semantic controls, rechecking each step against the live screen before running it.
4. **Verify** with native checks. A successful click is not reported as a completed goal.
5. **Replan** or stop safely. Uncertain consequential actions are never repeated, and risky commands (delete, trash, quit, send) are refused.

Follow-ups like "do that again" or "change it back" are resolved per conversation. Long tasks run in the background, and the island shows their progress.

## Thozha Pointer

Thozha Pointer is the visual guidance layer. A smooth ghost cursor moves naturally to semantic targets and highlights them. It supports step-by-step teaching ("show me where it is") and visible confirmation of physical actions. Teaching and execution are separate intents, and pointing never bypasses an approval surface.

## Multi-agent execution

Complex objectives become background tasks managed by a supervisor. Parent tasks can spawn researcher, coder and verifier agents. Every task records its owning conversation, real events and a verified result. Nothing is shown as running unless it actually is. Coding jobs from the development agent appear in the same Activity list.

## Universal memory

- **Per conversation:** messages, context and task ownership.
- **Shared across conversations:** personal memories, preferences, communication style, approved instructions, voice settings and identity.
- "Remember this", "from now on" and "always…" are told apart from ordinary chat. Instructions can be edited, revoked or forgotten, the most recently reviewed one wins a conflict, and every version is kept.
- Instructions never expand authorization or override safety policies.

## Installation

**Requirements:** macOS on Apple Silicon, Python 3.12, a Gemini API key, and optionally the Codex CLI or an OpenAI key for background agents.

```bash
git clone https://github.com/vijayraghavan66/markthozha.git Thozha
cd Thozha
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
./tools/install_thozha_app.sh        # builds, signs and installs ~/Applications/Thozha.app
```

On first launch, enter your Gemini key in Settings, then grant Microphone, Accessibility and (only if you need it) Screen Recording when macOS asks.

**Configuration:** settings live in `config/api_keys.json`, which is git-ignored. Change most of them from the app's Settings rather than editing the file. Conversations and memory are stored under `memory/` and are never committed.

**Running tests:**

```bash
QT_QPA_PLATFORM=offscreen tools/run_tests.sh
```

## Screenshots

| Resting notch | Mini Thozha | Activity |
|---|---|---|
| ![Resting island](docs/definitive/notch_thozha_rest.png) | ![Mini Thozha](docs/mini_v2/live_hover.png) | ![Activity](docs/mini_v2/activity.png) |

Live acceptance evidence (task traces and timing) is in [`docs/verification/`](docs/verification/).

## Security and privacy

- **Your own keys:** credentials are stored locally and never logged. Diagnostics store only allowlisted structured fields, not raw tool output, transcripts or typed text.
- **Authorization:** consequential actions require approval. Screen sharing to a cloud model requires consent. Risky desktop commands are refused.
- **Screenshots:** temporary captures are deleted after use, including on failure or cancellation.
- **Local-only by default:** the companion API listens on loopback only, and there is no internet exposure.
- **No silent permission growth:** learned skills and instructions follow the same authorization rules as everything else.

## Roadmap

| Version | Focus | Status |
|---|---|---|
| 5.0 | Ambient interface and stability | Released |
| 5.1 | Multiple conversations, universal memory | Released |
| 5.4 | Voice reliability, unified identity | In progress |
| 5.5 / 5.5.1 | Generalized computer intelligence, execution latency | Released (`v5.5.1`) |
| 5.6 | Thozha Pointer redesign | Next |
| 6.0 | Advanced Teach Mode | Planned |
| 7.0 | Autonomous operator | Planned |
| 8.0 | Connected devices (Android, Windows, home) | Deferred |

Details, verification status and known limitations are in [`ROADMAP.md`](ROADMAP.md) and [`docs/RELEASE-5.5.1.md`](docs/RELEASE-5.5.1.md).

## License

Thozha is a **personal, non-commercial** project. It includes third-party code licensed under CC BY-NC 4.0, so commercial use is not permitted.

---

**[Credits and Licenses](CREDITS.md)** · [LICENSE](LICENSE) · © Vijay Raghavan P for original Thozha work
