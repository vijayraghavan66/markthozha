"""Single owner of assistant-made temporary screenshots.

Every screenshot Thozha takes for its *own* analysis is created here, in a
private 0700 directory, registered, and deleted when the caller is done --
on success, failure or cancellation. At start-up, leftovers from an
interrupted session are removed. Only files this module created (inside its
own directory, matching its own prefix) are ever deleted: user screenshots
and explicitly requested exports are never touched.

Deleting a local file does not delete copies already sent to a provider.
"""
from __future__ import annotations

import contextlib
import os
import tempfile
import threading
import time
from pathlib import Path

PREFIX = "thozha-cap-"
_lock = threading.Lock()
_live: set[Path] = set()


def capture_dir() -> Path:
    d = Path(tempfile.gettempdir()) / f"thozha_captures_{os.getuid()}"
    d.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        os.chmod(d, 0o700)
    except OSError:
        pass
    return d


def new_path(suffix: str = ".png") -> Path:
    fd, name = tempfile.mkstemp(prefix=PREFIX, suffix=suffix, dir=str(capture_dir()))
    os.close(fd)
    p = Path(name)
    with _lock:
        _live.add(p)
    return p


def _owned(p: Path) -> bool:
    try:
        return p.parent.resolve() == capture_dir().resolve() and p.name.startswith(PREFIX)
    except OSError:
        return False


def release(path) -> bool:
    """Delete an assistant-owned capture. Refuses anything it did not create."""
    if not path:
        return False
    p = Path(path)
    with _lock:
        _live.discard(p)
    if not _owned(p):
        return False
    try:
        p.unlink(missing_ok=True)
        return True
    except OSError:
        return False


@contextlib.contextmanager
def temporary(suffix: str = ".png"):
    """``with temporary() as path:`` -- removed however the block exits."""
    p = new_path(suffix)
    try:
        yield p
    finally:
        release(p)


def sweep_stale(max_age_s: float = 0.0) -> int:
    """Remove leftovers from interrupted sessions. Only our own directory."""
    n = 0
    cutoff = time.time() - max_age_s
    with _lock:
        live = set(_live)
    for p in capture_dir().glob(PREFIX + "*"):
        if p in live:
            continue
        try:
            if p.stat().st_mtime <= cutoff:
                p.unlink()
                n += 1
        except OSError:
            pass
    # legacy fixed-name temp files from earlier builds (assistant-owned names)
    tmp = Path(tempfile.gettempdir())
    for legacy in [tmp / "thozha_browser_screenshot.png",
                   tmp / "thozha_screens" / "screenshot.png",
                   *tmp.glob("thozha_debug_*.png")]:
        try:
            if legacy.is_file():
                legacy.unlink()
                n += 1
        except OSError:
            pass
    return n


def release_all() -> int:
    with _lock:
        live = list(_live)
    return sum(release(p) for p in live)
