"""One-off branding pass (kept for auditability; safe to re-run, idempotent).

Replaces inherited product branding (JARVIS / Mark LVIII / HeyClicky) in
user-facing strings, log prefixes, comments and class names, while leaving
compatibility identifiers alone: on-disk paths holding user data, wire
protocols the Android companion signs, crypto salts, launchd/registry keys of
existing installs, and the pretrained "Hey Jarvis" wake-word model name.
"""
from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Lines containing any of these are compatibility identifiers or accurate
# technical / attribution facts and are never rewritten.
PROTECTED = (
    "Hey Jarvis", "hey_jarvis", "Hey_Jarvis", "JARVIS-DASHBOARD", "JARVIS_AI",
    "JARVISReminder", "com.jarvis", "jarvis.desktop", "jarvis-cloud",
    "jarvis-pairing", "openjarvis-pairing", ".jarvis_", "jarvis_token",
    "jarvis_key", "jarvis_device_token", "/v1/jarvis", "_INHERITED",
    "NOT Jarvis", "jarvis.ico", "jarvis.key", "jarvis.crt", "ORGANIZATION_NAME",
    "FatihMakes", "CC BY-NC", "upstream", "UPSTREAM", "Based on", "derived",
    "Derived", "Provenance", "provenance", "Just A Rather",
    'display.replace(".", "") == "JARVIS"', 'assistant_name": "JARVIS"',
    'assistant_name({"assistant_name"', "OpenJarvis-style", "OpenJarvis",
)

WORD = re.compile(r"(?<![\w\-./])(JARVIS|Jarvis)(?![\w\-/])")
MARK = re.compile(r"\bMark LVIII\b|\bMARK LVIII\b")


def rewrite(text: str, is_code: bool) -> str:
    out = []
    for line in text.splitlines(keepends=True):
        new = line.replace("[JARVIS]", "[Thozha]")
        new = new.replace("JarvisLive", "ThozhaLive").replace("JarvisUI", "ThozhaUI")
        new = new.replace("HeyClicky", "Thozha Pointer")
        if not any(p in line for p in PROTECTED):
            new = WORD.sub("Thozha", new)
            if is_code:
                new = MARK.sub("Thozha", new)
        out.append(new)
    return "".join(out)


def main() -> int:
    files = subprocess.run(["git", "-C", str(ROOT), "ls-files"],
                           capture_output=True, text=True, check=True).stdout.split()
    changed = 0
    for rel in files:
        if rel.startswith(("work/", "memory/", "docs/verification/")) or rel in (
                "LICENSE", "CREDITS.md", "tools/rebrand_pass.py"):
            continue
        p = ROOT / rel
        if p.suffix not in (".py", ".html", ".js", ".sh", ".md", ".txt", ".m") or not p.is_file():
            continue
        # Historical research/provenance docs describe upstream projects by name.
        if rel.startswith("docs/") and ("PROVENANCE" in rel or "RESEARCH" in rel):
            continue
        src = p.read_text(encoding="utf-8")
        dst = rewrite(src, is_code=p.suffix != ".md")
        if dst != src:
            p.write_text(dst, encoding="utf-8")
            changed += 1
    print(f"rewrote {changed} files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
