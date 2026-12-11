# Thozha 4.0 local setup

This is the personal, non-commercial Mark-based branch. Keep it separate from
the existing Thozha Revenue Mode checkout.

## macOS first run

From the repository root:

```sh
python3.12 -m venv .venv
.venv/bin/python -m pip install --upgrade pip
.venv/bin/python -m pip install -r requirements.txt
codex login
./run.sh
```

The branch-local `.venv` keeps dependencies out of the original Mark LVIII
environment. On macOS, `./run.sh` opens the local `Thozha 4.0.app` bundle; if
needed, it builds the small native launcher with Xcode's `clang` and signs it
with the dedicated CA:FALSE Thozha code-signing identity in the login Keychain.
Its designated requirement uses bundle ID `com.vijay.thozha3` and remains stable
across rebuilds. The 4.0 display name intentionally reuses this same bundle ID
and signing identity so macOS permissions survive the version label change.
Use `./run.sh --console` only for development; that runs under
the Python identity and has different macOS permission records. The launcher
does not bundle Python, so it still needs the repository `.venv`.

`faster-whisper` is included for the keyless speech fallback; the `base` model
downloads on first use into ignored `memory/whisper_models/`. Whisper runs on
CPU using int8. The OS voice speaks answers through macOS `say`.

## Choosing a conversation engine

- With a Gemini key, Gemini Live remains the real-time voice default. Enter the
  key in the first-run secure field or in the provider settings; it is stored
  in ignored `config/api_keys.json` with private file permissions.
- Without a Gemini key, choose **NO GEMINI KEY — CHOOSE ANOTHER ENGINE**. A
  clean configuration uses local Whisper speech recognition, your existing
  signed-in Codex CLI for the language model, and the macOS system voice.
- Codex CLI does not need an OpenAI API key. It does send recognized text and
  user requests to the Codex service through the account already signed in to
  Codex CLI. Audio stays on the Mac in the Whisper path. Screenshots sent via
  `computer_use` also go to that service.
- Ollama is not selected by default. Existing provider selections are kept.

The keyless Codex pipeline has more turn latency than Gemini Live. In the live
Mac smoke, a short text reply took about 7 seconds to generate. A warm Whisper
base-model load was under 1 second; the first model download took longer.

## Mic, screen, and computer use

The app uses an always-listening pipeline while unmuted; push-to-talk is off by
default. Use F4 or the on-screen mic button to mute, and Escape to stop the
current response. Enable **Microphone**, **Accessibility**, and **Screen & System
Audio Recording** for **Thozha 4.0** in System Settings → Privacy & Security.
Screen capture and desktop input stay unavailable until their switches are on
and the app is restarted. The microphone switch is on in the current user
settings; live speech still needs verification in the running app. The app's
TCC diagnostics are read-only and do not reset or bypass permission decisions.

If macOS asks for an administrator password to modify the privacy list, enter
it directly in System Settings. Do not enter it into Thozha or a chat. Use
`Thozha 4.0.app` rather than `--console` for acceptance so the permission
belongs to the stable app bundle instead of Python 3.12.

Codex CLI `computer_use` is a separate visual action. It captures a fresh
screenshot and asks the signed-in CLI for a bounded plan; Mark's `screenact`
dispatcher performs the native input and the ghost cursor reflects actual
dispatches. Unlock the Mac before using computer control. The tool does not
bypass the macOS lock screen.

## Android and remote control

Android is optional. The desktop assistant runs without a phone. Its companion
pairing gateway stays closed until enabled in Setup and is limited to USB
loopback in this milestone. A phone has not been physically paired in the
current acceptance.

The separate Remote Control dashboard also stays closed until its Setup button
is used. That explicit action starts it with TLS and a one-time pairing key.
Each phone may need to trust the local certificate.

## Windows and unsupported build profiles

The shared Mark code remains in the branch, but this environment has only been
physically tested on macOS. Windows, Linux, Android, and development-worker
profiles must not be treated as accepted from compilation or mocked tests.
Generated project source is not executed by the host; Python/JSON syntax checks
and a loopback static preview are available, while dependency installation and
build/test execution are not yet supported profiles.

See [the feature matrix](THOZHA_3_FEATURE_MATRIX.md), [computer-use notes](THOZHA_3_COMPUTER_USE.md),
[memory/history format](THOZHA_3_MEMORY_HISTORY.md), and [provenance ledger](THOZHA_3_PROVENANCE.md).
