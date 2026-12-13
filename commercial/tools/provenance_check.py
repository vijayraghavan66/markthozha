#!/usr/bin/env python3
"""Release-blocking provenance gate for the Thozha commercial edition.

Fails (exit 1) if commercial/app or commercial/pointer:
  * imports a module outside the Apple-framework allowlist,
  * declares any SwiftPM package dependency,
  * contains a forbidden identifier inherited from the restricted personal edition,
  * shares any 6-line normalised window with Python sources of the personal edition.
Also writes commercial/SBOM.json listing every component and its licence.
"""
import hashlib, json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
COMMERCIAL = [ROOT / "commercial/app", ROOT / "commercial/pointer"]
ALLOWED_IMPORTS = {"Foundation", "SwiftUI", "AppKit", "ApplicationServices", "Security", "CryptoKit", "UserNotifications",
                   "XCTest", "QuartzCore", "CoreGraphics", "Combine", "AVFoundation", "Speech", "ScreenCaptureKit",
                   "CoreAudio", "AudioToolbox", "SceneKit", "Darwin", "LocalAuthentication", "CoreFoundation",
                   "ThozhaCore", "ThozhaAX", "PackageDescription"}
FORBIDDEN = re.compile(r"\b(jarvis|JarvisLive|JarvisUI|mark[_ ]?lviii|FatihMakes|heyclicky)\b", re.I)
PERSONAL_DIRS = ["actions", "agents", "core", "gui", "memory", "providers", "main.py", "ui.py"]


def swift_files():
    for d in COMMERCIAL:
        yield from (p for p in d.rglob("*.swift") if ".build" not in p.parts)


def norm(line):
    return re.sub(r"\s+", "", line)


def windows(lines, n=6):
    ls = [norm(l) for l in lines if len(norm(l)) > 12]
    return {hashlib.sha1("".join(ls[i:i + n]).encode()).hexdigest() for i in range(max(0, len(ls) - n + 1))}


def main():
    problems = []
    for f in swift_files():
        text = f.read_text(errors="ignore")
        for m in re.finditer(r"^\s*(?:@testable\s+)?import\s+(\w+)", text, re.M):
            if m.group(1) not in ALLOWED_IMPORTS:
                problems.append(f"{f.relative_to(ROOT)}: import {m.group(1)} not allowlisted")
        code_only = "\n".join(l for l in text.splitlines() if not l.lstrip().startswith("//"))
        if FORBIDDEN.search(code_only):
            problems.append(f"{f.relative_to(ROOT)}: forbidden inherited identifier")
        if f.name == "Package.swift" and re.search(r"\.package\(", text):
            problems.append(f"{f.relative_to(ROOT)}: third-party package dependency")

    personal = set()
    for d in PERSONAL_DIRS:
        p = ROOT / d
        for f in ([p] if p.is_file() else p.rglob("*.py") if p.exists() else []):
            personal |= windows(f.read_text(errors="ignore").splitlines())
    for f in swift_files():
        overlap = windows(f.read_text(errors="ignore").splitlines()) & personal
        if overlap:
            problems.append(f"{f.relative_to(ROOT)}: {len(overlap)} code windows shared with personal edition")

    sbom = {"product": "Thozha Preview", "components": [
        {"name": "Thozha commercial sources", "path": "commercial/app, commercial/pointer",
         "licence": "Proprietary (Vijay Raghavan P)", "files": sorted(str(f.relative_to(ROOT)) for f in swift_files())},
        {"name": "Apple system frameworks", "licence": "Apple SDK licence (system-provided, not redistributed)",
         "items": sorted(ALLOWED_IMPORTS - {"ThozhaCore", "ThozhaAX", "PackageDescription", "XCTest"})},
    ], "third_party_packages": []}
    if "--no-write" not in sys.argv[1:]:
        (ROOT / "commercial/SBOM.json").write_text(json.dumps(sbom, indent=2) + "\n")

    if problems:
        print("PROVENANCE GATE: FAIL"); [print(" -", p) for p in problems]; return 1
    print(f"PROVENANCE GATE: PASS ({sum(1 for _ in swift_files())} Swift files, 0 third-party packages)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
