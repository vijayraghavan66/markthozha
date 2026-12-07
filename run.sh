#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ ! -x .venv/bin/python ]]; then
  echo "Thozha 3.0 Python environment is missing. Create it with:"
  echo "  python3.12 -m venv .venv"
  echo "  .venv/bin/python -m pip install -r requirements.txt"
  exit 1
fi

# `./run.sh --setup` opens the masked Gemini Live key/provider panel.
exec .venv/bin/python main.py "$@"
