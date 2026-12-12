"""Reasoning provider adapter (Codex CLI) with schema-constrained output.

Uses only the CLI's supported interface; never reads credential files.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import time
from dataclasses import dataclass


@dataclass
class Call:
    text: str
    seconds: float


class ReasoningError(Exception):
    pass


def codex_path() -> str | None:
    return shutil.which("codex") or next((p for p in ("/opt/homebrew/bin/codex", "/usr/local/bin/codex") if os.path.exists(p)), None)


def _user_model() -> str | None:
    home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    try:
        for line in open(os.path.join(home, "config.toml"), encoding="utf-8"):
            if line.startswith("model ") or line.startswith("model="):
                return line.split("=", 1)[1].strip().strip('"') or None
    except OSError:
        return None
    return None


def run(prompt: str, schema: dict | None = None, images: list[str] | None = None,
        fast: bool = True, timeout: float = 240, cwd: str | None = None, writable: bool = False) -> Call:
    exe = codex_path()
    if not exe:
        raise ReasoningError("Codex CLI is not installed.")
    with tempfile.TemporaryDirectory(prefix="thozha-reason-") as tmp:
        out = os.path.join(tmp, "last.txt")
        args = [exe, "exec", "--skip-git-repo-check", "--color", "never", "--ephemeral",
                "-s", "workspace-write" if writable else "read-only"]
        if fast:
            args += ["--ignore-user-config", "-c", 'model_reasoning_effort="low"']
            if m := _user_model():
                args += ["-m", m]
        if schema:
            sp = os.path.join(tmp, "schema.json")
            json.dump(schema, open(sp, "w"))
            args += ["--output-schema", sp]
        for img in images or []:
            args += ["-i", img]
        args += ["-o", out, "-"]
        t0 = time.perf_counter()
        try:
            r = subprocess.run(args, input=prompt, capture_output=True, text=True, timeout=timeout, cwd=cwd or tmp)
        except subprocess.TimeoutExpired as e:
            raise ReasoningError(f"Codex timed out after {timeout:.0f}s") from e
        dt = time.perf_counter() - t0
        text = open(out, encoding="utf-8").read() if os.path.exists(out) else ""
        if r.returncode != 0 or not text.strip():
            raise ReasoningError((r.stderr or r.stdout)[-300:].strip() or f"Codex exited {r.returncode}")
        return Call(text, dt)
