"""Private local-data writes shared by config, memory, and history stores."""
from __future__ import annotations

import os
import tempfile
from pathlib import Path


def ensure_private_dir(path: Path | str) -> Path:
    """Create/repair an owner-only POSIX directory; preserve Windows ACLs."""
    path = Path(path)
    if path.is_symlink():
        raise OSError("private data directory must not be a symbolic link")
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    if path.is_symlink() or not path.is_dir():
        raise OSError("private data path is not an ordinary directory")
    if os.name != "nt":
        os.chmod(path, 0o700)
    return path


def ensure_private_file(path: Path | str) -> Path:
    """Repair an existing ordinary file to owner-only POSIX permissions."""
    path = Path(path)
    if path.is_symlink() or not path.is_file():
        raise OSError("private data path must be an ordinary file")
    if os.name != "nt":
        os.chmod(path, 0o600)
    return path


def write_private_text(path: Path | str, text: str, *,
                       private_parent: bool = True) -> None:
    """Atomically replace a private text file with restrictive mode from birth.

    Exports can set `private_parent=False` so a user-selected destination
    directory keeps its existing permissions while the exported file is 0600.
    """
    path = Path(path)
    if private_parent:
        parent = ensure_private_dir(path.parent)
    else:
        parent = path.parent
        parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        raise OSError("private data file must not be a symbolic link")
    fd, name = tempfile.mkstemp(prefix=f".{path.name}-", suffix=".tmp", dir=str(parent))
    temporary = Path(name)
    try:
        if os.name != "nt":
            os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(str(text))
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        if os.name != "nt":
            os.chmod(path, 0o600)
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            temporary.unlink()
        except OSError:
            pass
        raise


def append_private_text(path: Path | str, text: str) -> None:
    """Append without following a pre-existing symlink or exposing new bytes."""
    path = Path(path)
    ensure_private_dir(path.parent)
    if path.is_symlink():
        raise OSError("private data file must not be a symbolic link")
    flags = os.O_APPEND | os.O_CREAT | os.O_WRONLY
    flags |= getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags, 0o600)
    try:
        if os.name != "nt":
            os.fchmod(fd, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as stream:
            stream.write(str(text))
            stream.flush()
            os.fsync(stream.fileno())
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        raise
