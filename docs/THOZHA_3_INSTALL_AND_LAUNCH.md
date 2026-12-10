# Thozha 3.0 launch requirements

The checked-in `Thozha 3.0.app` is a macOS launcher for this project tree. It is
not a self-contained application bundle: it starts `main.py` with the Python
environment at `.venv/bin/python` relative to the project root. Keep the app
bundle in the repository directory tree; copying only the `.app` elsewhere
will not carry its runtime or configuration with it.

## First setup

From the project root, create the supported Python environment and install the
declared dependencies:

```sh
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
```

Then open the secure provider panel directly:

```sh
./run.sh --setup
```

Enter the Gemini API key in the masked field and click **SAVE & APPLY**. The
key remains in the ignored local `config/api_keys.json`; it is not part of the
repository. A normal `./run.sh` launch does not open Setup.

The app bundle accepts `--setup` when launched with command-line arguments,
for example `open -a "Thozha 3.0.app" --args --setup`. The bundle checks for the
local Python environment and records launch diagnostics in
`~/Library/Logs/Thozha-3.0.log` with owner-only file permissions.

The process acquires a per-user `Thozha 3.0` lock before creating its window.
It refuses a second Thozha 3.0 process but uses no lock shared with the
separate Mark LVIII installation.

## macOS privacy access

On 2026-12-10, a TCC log attributed a microphone request from the Python child
to responsible app `com.vijay.thozha3` and reported it allowed. That evidence is
specific to microphone access; it does not establish Accessibility or Screen
Recording status. If Thozha reports one of those unavailable, check the
corresponding **System Settings → Privacy & Security** entry for the signed
Thozha 3.0 app. Launch with `./run.sh` so the stable bundle remains responsible;
`--console` is a development path. This project does not modify TCC state or
reset permissions.

## Existing credentials and Codex

Gemini settings stay in the project’s ignored local config. Codex CLI uses its
existing sign-in store through `CODEX_HOME`; Thozha does not copy Codex
authentication files. The launch wrapper does not print or export API keys.
