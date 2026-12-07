# Thozha 3.0 feature and acceptance matrix

Status is deliberately split between source implementation, automated checks,
real provider use, and device-level acceptance. A passing unit test is not a
physical acceptance result.

| Area / acceptance | Branch status | Evidence and remaining boundary |
|---|---|---|
| Mark baseline and license | Verified | Branch is based on Mark LVIII `87ae1c6c50acbbee19020fe646b0f04512a70635`, still upstream `main`; Mark-derived changes remain personal/non-commercial. The existing Thozha checkout and Revenue Mode were not modified. |
| Gemini Live and voice continuity | Implemented; not live-authenticated | Gemini Live remains the fast, primary conversation engine when a Gemini key is configured. Codex CLI is reserved for the keyless text fallback, explicit screenshot-driven computer use, and coding tasks; it does not replace Gemini Live when configured. Gemini quota, live audio quality, and reconnection need acceptance after the key is entered. |
| Keyless Codex conversation | Live Mac source-app verified | The no-key setup selected Codex CLI + local Whisper + macOS system voice. A real `gpt-6-luna` response to “Hey Jarvis, how are you?” appeared in the app; Whisper loaded and the system TTS path ran. This slower turn-by-turn fallback does not replace Gemini Live when available. |
| Microphone input | TCC denial detected; spoken acceptance pending | Apple `AVCaptureDevice` and `AVAudioApplication` read-only checks report microphone permission `denied` for the Python 3.12 process, despite the System Settings list showing a `python3.12` switch on. The app now marks the mic unavailable and skips capture instead of claiming it is live. No audio test will run today per the user's instruction. |
| Native application launch | Live Mac verified | The assistant opened Calculator; the Calculator window and controls were visible through accessibility inspection. |
| Screenshot-driven Codex computer use | Implemented; native click acceptance pending | Capability guidance sends visual tasks through `computer_control` → signed-in Codex CLI → Mark `screenact`. A live Calculator run brought the app forward but repeated clicks on the `7` key and ended at the action-plan limit; accessibility showed `7,77,777`, so the requested Clear action was not verified. The loop now stops before dispatching a repeated click target and stops if the next screenshot is unchanged. Retest the updated source after restarting the app. |
| Screen understanding and region capture | Implemented; selected-region acceptance pending | Existing screen and region tools remain available. The text-only Codex provider receives screenshots only through the separate `computer_use` action; the chosen provider receives the captured image. |
| Web and GitHub research | Implemented; partial live acceptance | A real in-app Atticus research request returned public links. `repo_research` uses unauthenticated GitHub API reads bounded to 2 MB for README data; source and rate-limit tests pass. Public-repository background agents do not receive personal memory tools. |
| Background tasks and recovery | Implemented; automated verification | Mark's durable task engine persists progress, reports, cancellation and recovery. Input copies preserve duplicate filenames and enforce per-file and total-byte limits. Recovery and task-state tests pass. |
| Specialized subagents | Implemented; automated verification | Researcher, coder, and verifier child roles use bounded, persisted tasks and artifact handoff. Live app-created multi-agent completion has not yet been observed. Verifier currently performs independent static review; it does not execute candidate builds/tests. |
| Software project creation | Source generation and static preview implemented | Codex can write a new empty project workspace, run static syntax checks, and serve static HTML on loopback. `dev_agent mode=profiles` now labels static-web, Python-source, and other languages by actual verification coverage. It does not install dependencies or execute generated code. Java, Android, Node/React, and full-stack builds are not advertised as verified. |
| Independent project verification | Implemented as a separate static verifier task | Child workspaces and outputs are separated; automated scheduler integration passes. Build execution and browser interaction testing are not part of the verifier yet. |
| Reviewed reusable workflows | Implemented; automated verification | Workflows are typed, default disabled, versioned, owner-approved in Setup, and restricted to app launch/window management. Exact trigger phrases use a deterministic local fast path; tampered actions are rejected. |
| Persistent conversation history | Implemented; automated/UI verification | Completed text turns only; search, per-conversation deletion, export/import, and a 100 MB cap are present. At capacity, new saves stop with a visible warning; old rows are not silently deleted. Labeled credentials, audio, screenshots, prompts, and tool arguments are not archived. Explicit history lookup is a user-triggered tool and returns untrusted text. |
| Reviewed memory | Implemented; automated/UI verification | Existing facts can be listed, edited, deleted, exported/imported, and cleared. Labeled credentials and common token patterns are redacted before prompt use. |
| Startup briefing | Opt-in by default | New installs do not run an unsolicited briefing. Existing saved preferences are preserved and the routine state is reconciled to that preference on startup. |
| HeyClicky / visible cursor | Mark-native observer implemented | No HeyClicky source was copied. The passive ghost cursor receives only real screenact dispatch events. Native point mapping tests pass; live on-screen action acceptance is blocked until the Mac is unlocked. |
| Web interface | Existing authenticated dashboard is now opt-in | The listener is not started with the assistant. Pressing Remote Control starts it under HTTPS and the existing pairing flow. Web history/memory/task administration is not yet integrated. |
| Android companion | Optional; transport implemented | USB-loopback pairing, owner approval, task status/cancel, and scoped Codex development routes exist. No Android device is connected; no Wi-Fi TLS gateway or physical pairing acceptance is claimed. |
| macOS permissions | Process checks and source-app use verified | Read-only Accessibility and Screen Recording preflights returned granted; capture and native pointer movement passed in the branch interpreter. The packaged app bundle identity and screenshot-click flow still need acceptance. |
| Windows and Linux | Shared code/tests only | OS-specific code is retained, but no physical Windows or Linux acceptance was run in this environment. |
| Performance | Partial measurements | On this M5 Mac, a warm local Whisper base model loaded in under 1 s using CPU int8 and five threads; initial model loading took about 16 s. A real Codex text response took about 7 s to generate. Gemini Live latency is unmeasured without a key; a complete CPU/RAM profile remains open. |
| Remote connectivity and security | Implemented boundaries; physical network test pending | Companion listener is off by default and loopback-only. The LAN dashboard no longer starts with the app; its Setup button starts it under TLS. No public tunnel or cloud service is provisioned. |

## Immediate local acceptance

1. Unlock the Mac directly; computer-use automation will not bypass the lock screen.
2. Start the branch from `/Users/vijay-25589/Projects/Thozha-3.0` with
   `.venv/bin/python main.py`.
3. If the first-run screen appears, choose **NO GEMINI KEY — CHOOSE ANOTHER
   ENGINE** for the signed-in Codex + local Whisper path, or enter the Gemini
   key in that secure Setup field.
4. Verify the status strip says the chosen engine/model, MIC state, and that no
   unsolicited briefing starts.
5. Speak one short question and confirm the recognized text, model response,
   and speaker output. Then try “Open Calculator” and verify its window.
6. For a visual action, ask for a harmless click in Calculator. Confirm the
   ghost cursor follows the actual dispatched pointer and verify the visible
   result. Press Esc to interrupt.
7. Only after that local test, pair an Android device from Setup if desired;
   desktop operation does not require a phone.
