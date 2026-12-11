"""Open a named file or folder the way a double-click would, by path.

Resolving through the filesystem is far more reliable than finding an icon in
the Accessibility tree (desktop icons are often outside any window scan).
"""
from __future__ import annotations

import os
import subprocess
import unicodedata
from pathlib import Path

_ROOTS = ("Desktop", "Documents", "Downloads", "")


def _norm(s: str) -> str:
    s = unicodedata.normalize("NFC", str(s or "")).casefold()
    return " ".join(s.replace("_", " ").replace("-", " ").split())


def resolve(name: str, roots=None) -> list[Path]:
    """Exact (normalized) matches for `name` directly inside common folders."""
    raw = str(name or "").strip().strip('"\'')
    if not raw:
        return []
    p = Path(os.path.expanduser(raw))
    if p.is_absolute() and p.exists():
        return [p]
    want = _norm(raw.rstrip("/"))
    for suffix in (" folder", " file"):
        if want.endswith(suffix):
            want_alt = want[: -len(suffix)]
            break
    else:
        want_alt = want
    home = Path.home()
    hits: list[Path] = []
    for r in roots or _ROOTS:
        base = home / r if r else home
        try:
            for child in base.iterdir():
                if child.name.startswith("."):
                    continue
                n = _norm(child.name)
                stem = _norm(child.stem) if child.is_file() else n
                if want in (n, stem) or want_alt in (n, stem):
                    hits.append(child)
        except OSError:
            continue
        if hits:  # earlier roots win (Desktop first)
            break
    return hits


def open_named(name: str) -> tuple[bool, str, Path | None]:
    hits = resolve(name)
    if not hits:
        return False, f"no file or folder named {name!r} in Desktop/Documents/Downloads/home", None
    if len(hits) > 1:
        return False, "ambiguous: " + ", ".join(str(h) for h in hits[:5]), None
    path = hits[0]
    if path.suffix == ".app":
        return False, "that is an application", None
    try:
        r = subprocess.run(["/usr/bin/open", str(path)], capture_output=True, text=True, timeout=10)
    except Exception as exc:
        return False, f"open failed: {exc}", path
    if r.returncode != 0:
        return False, f"open failed: {(r.stderr or '').strip()[:160]}", path
    return True, f"opened {path}", path
