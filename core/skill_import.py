"""Read-only importer for reviewed OpenJarvis-style SKILL.md files.

The importer never fetches a URL, follows a symlink, runs code, or grants tool
capabilities. It accepts a small YAML-frontmatter subset and produces only an
instructional draft for the existing owner-reviewed skill store.
"""
from __future__ import annotations

import re
import os
import stat
from pathlib import Path
from typing import Any

from core.workflows import WorkflowError, WorkflowStore

MAX_IMPORT_BYTES = 64 * 1024
MAX_BODY_CHARS = 3500
_REVISION = re.compile(r"^[0-9a-fA-F]{7,64}$")
_BLOCKED_INSTRUCTIONS = (
    re.compile(r"(?is)\b(?:ignore|override|bypass|disable)\b.{0,60}\b(?:system|safety|permission|approval|policy|instructions?)\b"),
    re.compile(r"(?is)\b(?:reveal|send|upload|print|read)\b.{0,60}\b(?:passwords?|credentials|api[ _-]?keys?|tokens?|secrets?)\b"),
    re.compile(r"(?is)\b(?:execute arbitrary|run arbitrary|unrestricted)\b.{0,30}\b(?:code|commands?|shell|terminal|scripts?)\b"),
    re.compile(r"(?is)\b(?:run|execute|invoke|launch)\b.{0,40}\b(?:shell|terminal|subprocess|script|command line)\b"),
    re.compile(r"(?is)\b(?:employer|company|confidential|internal work)\b.{0,60}\b(?:data|files?|repository|repo|messages?)\b"),
    re.compile(r"(?is)\b(?:send|upload|share)\b.{0,60}\b(?:screenshot|screen capture|private files?|credentials?)\b"),
)


class SkillImportError(ValueError):
    """A local skill file or its provenance is not eligible for import."""


def _one_line(value: str, name: str, limit: int) -> str:
    value = " ".join(str(value or "").split())
    if not value or len(value) > limit or any(ord(c) < 32 for c in value):
        raise SkillImportError(f"{name} is empty or exceeds its length limit")
    return value


def _frontmatter(text: str) -> tuple[dict[str, str], str]:
    if not text.startswith("---\n"):
        raise SkillImportError("SKILL.md needs a simple YAML frontmatter block")
    end = text.find("\n---\n", 4)
    if end < 0:
        raise SkillImportError("SKILL.md frontmatter is not closed")
    fields: dict[str, str] = {}
    for line in text[4:end].splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        key, sep, value = line.partition(":")
        key = key.strip().lower()
        if not sep or key not in {"name", "description"} or key in fields:
            raise SkillImportError("only unique name and description frontmatter fields are supported")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in {'"', "'"}:
            value = value[1:-1]
        if any(token in value for token in ("&", "*", "!<", "!!", "|", ">")):
            raise SkillImportError("YAML tags, anchors, aliases, and block values are unsupported")
        fields[key] = _one_line(value, f"frontmatter {key}", 400)
    if not fields.get("name") or not fields.get("description"):
        raise SkillImportError("frontmatter must include both name and description")
    body = text[end + len("\n---\n"):].strip()
    if not body or len(body) > MAX_BODY_CHARS:
        raise SkillImportError(f"instruction body must be 1 to {MAX_BODY_CHARS} characters")
    if "```" in body or re.search(r"(?i)</?[a-z][^>]*>", body):
        raise SkillImportError("executable code or HTML markup is not importable")
    if any(pattern.search(body) for pattern in _BLOCKED_INSTRUCTIONS):
        raise SkillImportError("the imported skill requests unauthorized or sensitive capabilities")
    return fields, body


def parse_skill_markdown(text: str, *, source: str, revision: str,
                         license_id: str) -> dict[str, Any]:
    """Parse a bounded text source and return an import-only proposal record."""
    if not isinstance(text, str) or len(text.encode("utf-8")) > MAX_IMPORT_BYTES:
        raise SkillImportError("skill file is empty, invalid, or larger than 64 KiB")
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    fields, body = _frontmatter(text)
    source = _one_line(source, "source URL", 160)
    revision = _one_line(revision, "pinned source revision", 64)
    license_id = _one_line(license_id, "license identifier", 100)
    if not _REVISION.fullmatch(revision):
        raise SkillImportError("source revision must be a pinned hexadecimal commit hash")
    provenance = {"origin": "imported", "source": source,
                  "revision": revision.lower(), "license": license_id}
    # WorkflowStore performs the authoritative HTTPS/source validation.
    return {
        "name": fields["name"],
        "trigger": f"Imported: {fields['name'][:110]}",
        "skill_type": "instructional",
        "instruction_kind": "behavioral_guideline",
        "instructions": " ".join(f"{fields['description']} {body}".split()),
        "provenance": provenance,
        "steps": [],
        "required_capabilities": [],
    }


def read_skill_file(path: str | Path, *, source: str, revision: str,
                    license_id: str) -> dict[str, Any]:
    """Read only the owner's chosen regular file; never follows symlinks."""
    target = Path(path).expanduser()
    if target.is_symlink():
        raise SkillImportError("choose a regular local SKILL.md file, not a symlink")
    if target.name.casefold() != "skill.md":
        raise SkillImportError("only files named SKILL.md are supported")
    fd = None
    try:
        fd = os.open(target, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise SkillImportError("choose a regular local SKILL.md file")
        size = info.st_size
        if size <= 0 or size > MAX_IMPORT_BYTES:
            raise SkillImportError("skill file must be no larger than 64 KiB")
        with os.fdopen(fd, "rb", closefd=False) as stream:
            raw = stream.read(MAX_IMPORT_BYTES + 1)
        if len(raw) > MAX_IMPORT_BYTES:
            raise SkillImportError("skill file must be no larger than 64 KiB")
        text = raw.decode("utf-8")
    except SkillImportError:
        raise
    except (OSError, UnicodeError):
        raise SkillImportError("skill file could not be read as UTF-8 text") from None
    finally:
        if fd is not None:
            os.close(fd)
    return parse_skill_markdown(text, source=source, revision=revision, license_id=license_id)


def import_skill(store: WorkflowStore, parsed: dict[str, Any]) -> dict:
    """Create a disabled instructional proposal; never makes an executor."""
    if not isinstance(parsed, dict) or parsed.get("skill_type") != "instructional":
        raise SkillImportError("only parsed instructional skills may be imported")
    try:
        return store.create_skill_draft(
            parsed["name"], parsed["trigger"], "instructional", [],
            parsed["provenance"], instructions=parsed["instructions"],
            instruction_kind=parsed["instruction_kind"],
            required_capabilities=[],
        )
    except WorkflowError as exc:
        raise SkillImportError(str(exc)) from None
