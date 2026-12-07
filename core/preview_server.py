"""Loopback-only, static project preview with a restrictive browser policy.

This server never executes project code. It serves one approved project folder
over 127.0.0.1, blocks hidden files and symlinks, disables external network
requests from the preview page, and is owned/stopped by the assistant process.
"""
from __future__ import annotations

import atexit
import threading
import time
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, HTTPServer, SimpleHTTPRequestHandler
from pathlib import Path
from urllib.parse import unquote, urlsplit


MAX_INDEX_BYTES = 4 * 1024 * 1024
CSP = ("default-src 'self'; connect-src 'none'; img-src 'self' data:; "
       "media-src 'self'; style-src 'self' 'unsafe-inline'; "
       "script-src 'self' 'unsafe-inline'; font-src 'self' data:; "
       "form-action 'none'; frame-ancestors 'none'; object-src 'none'; base-uri 'none'")


class PreviewRefused(RuntimeError):
    """The requested folder is not a safe static-preview root."""


@dataclass(frozen=True)
class PreviewInfo:
    root: Path
    url: str
    started_at: float


@dataclass
class _RunningPreview:
    info: PreviewInfo
    server: HTTPServer
    thread: threading.Thread


_lock = threading.RLock()
_running: dict[Path, _RunningPreview] = {}


def _safe_root(project_dir: Path, approved_root: Path) -> Path:
    raw = Path(project_dir).expanduser()
    if raw.is_symlink():
        raise PreviewRefused("The preview directory cannot be a symbolic link.")
    try:
        root = Path(approved_root).expanduser().resolve()
        resolved = raw.resolve()
        relative = resolved.relative_to(root)
        if not relative.parts or any(part in ("", ".", "..") for part in relative.parts):
            raise PreviewRefused("The preview directory must be inside an approved project folder.")
        cursor = root
        for part in relative.parts:
            cursor = cursor / part
            if cursor.is_symlink():
                raise PreviewRefused("The preview path cannot contain symbolic links.")
    except OSError:
        raise PreviewRefused("The preview directory could not be inspected.") from None
    except ValueError:
        raise PreviewRefused("The preview directory must be inside the approved project root.") from None
    if not resolved.is_dir() or resolved == root or root not in resolved.parents:
        raise PreviewRefused("The preview directory is not an approved project folder.")
    index = resolved / "index.html"
    if index.is_symlink() or not index.is_file():
        raise PreviewRefused("A regular index.html file is required for a static preview.")
    try:
        if index.stat().st_size > MAX_INDEX_BYTES:
            raise PreviewRefused("index.html exceeds the 4 MB preview limit.")
    except OSError:
        raise PreviewRefused("index.html could not be inspected.") from None
    return resolved


def _handler(root: Path):
    class Handler(SimpleHTTPRequestHandler):
        server_version = "ThozhaPreview"
        sys_version = ""

        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(root), **kwargs)

        def translate_path(self, path: str) -> str:
            raw = unquote(urlsplit(path).path)
            if "\\" in raw or "\x00" in raw:
                return str(root / "__thozha_not_found__")
            parts = [part for part in raw.split("/") if part]
            if any(part in (".", "..") or part.startswith(".") for part in parts):
                return str(root / "__thozha_not_found__")
            candidate = root.joinpath(*parts)
            try:
                for parent in [candidate, *candidate.parents]:
                    if parent == root.parent:
                        break
                    if parent.is_symlink():
                        return str(root / "__thozha_not_found__")
                resolved = candidate.resolve()
                resolved.relative_to(root)
            except (OSError, ValueError):
                return str(root / "__thozha_not_found__")
            return str(resolved)

        def list_directory(self, _path):
            self.send_error(404, "Not found")
            return None

        def end_headers(self):
            self.send_header("Content-Security-Policy", CSP)
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Cache-Control", "no-store")
            super().end_headers()

        def do_POST(self):
            self.send_error(405, "Static preview only")

        def do_PUT(self):
            self.send_error(405, "Static preview only")

        def do_DELETE(self):
            self.send_error(405, "Static preview only")

        def do_PATCH(self):
            self.send_error(405, "Static preview only")

        def log_message(self, *_args):
            # No URL query strings or page-derived text in logs.
            return

    return Handler


def start_static_preview(project_dir: Path, *, approved_root: Path) -> PreviewInfo:
    root = _safe_root(Path(project_dir), Path(approved_root))
    with _lock:
        current = _running.get(root)
        if current and current.thread.is_alive():
            return current.info
        server = HTTPServer(("127.0.0.1", 0), _handler(root))
        server.timeout = 0.5
        thread = threading.Thread(target=server.serve_forever,
                                  kwargs={"poll_interval": 0.2},
                                  name="thozha-static-preview", daemon=True)
        info = PreviewInfo(root=root, url=f"http://127.0.0.1:{server.server_port}/",
                           started_at=time.time())
        _running[root] = _RunningPreview(info, server, thread)
        thread.start()
        return info


def stop_static_preview(project_dir: Path) -> bool:
    try:
        root = Path(project_dir).expanduser().resolve()
    except OSError:
        return False
    with _lock:
        roots = [candidate for candidate in _running
                 if candidate == root or root in candidate.parents]
        entries = [_running.pop(candidate) for candidate in roots]
    for entry in entries:
        entry.server.shutdown()
        entry.server.server_close()
        entry.thread.join(timeout=2.0)
    return bool(entries)


def active_previews() -> tuple[PreviewInfo, ...]:
    with _lock:
        return tuple(entry.info for entry in _running.values()
                     if entry.thread.is_alive())


def stop_all_previews() -> None:
    with _lock:
        roots = tuple(_running)
    for root in roots:
        stop_static_preview(root)


atexit.register(stop_all_previews)
