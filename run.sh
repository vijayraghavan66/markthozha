#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ ! -x .venv/bin/python ]]; then
  echo "Thozha 4.0 Python environment is missing. Create it with:"
  echo "  python3.12 -m venv .venv"
  echo "  .venv/bin/python -m pip install -r requirements.txt"
  exit 1
fi

# A terminal-launched Python process gets a different macOS TCC identity from
# the assistant app. Use the stable app bundle for normal launch so privacy
# permissions remain attached to the stable Thozha identity across restarts.
if [[ "$(uname -s)" == "Darwin" ]]; then
  if [[ "${1:-}" == "--console" ]]; then
    shift
    exec .venv/bin/python main.py "$@"
  fi
  app_bundle="$HOME/Applications/Thozha.app"
  launcher="$app_bundle/Contents/MacOS/Thozha"
  if [[ ! -x "$launcher" || macos/launcher.m -nt "$launcher" || tools/build_macos_app.sh -nt "$launcher" ]]; then
    ./tools/install_thozha_app.sh --no-open
  fi
  open -a "$app_bundle" --args "$@"
  exit 0
fi

# `./run.sh --setup` opens the masked Gemini Live key/provider panel.
exec .venv/bin/python main.py "$@"
