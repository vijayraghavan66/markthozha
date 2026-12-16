#!/usr/bin/env python3
"""Release-blocking provenance gate for the Thozha commercial edition.

Fails (exit 1) if commercial/app or commercial/pointer:
  * imports a module outside the Apple-framework allowlist,
  * declares any nonlocal SwiftPM package dependency,
  * contains a forbidden identifier inherited from the restricted personal edition,
  * shares any 6-line normalised window with Python sources of the personal edition.
Also writes commercial/SBOM.json listing every component and its licence.
"""
import hashlib, json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
COMMERCIAL = [ROOT / "commercial/app", ROOT / "commercial/pointer"]
ALLOWED_IMPORTS = {"Foundation", "SwiftUI", "AppKit", "ApplicationServices", "Security", "CryptoKit", "UserNotifications",
                   "XCTest", "QuartzCore", "CoreGraphics", "Combine", "AVFoundation", "Speech", "ScreenCaptureKit",
                   "CoreAudio", "AudioToolbox", "SceneKit", "Vision", "Darwin", "LocalAuthentication", "CoreFoundation",
                   "UniformTypeIdentifiers", "ThozhaCore", "ThozhaAX", "PackageDescription"}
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


def package_dependency_problems(manifest, text, commercial_root=ROOT / "commercial"):
    problems = []
    try:
        display_path = str(manifest.relative_to(ROOT))
    except ValueError:
        display_path = str(manifest)
    for match in re.finditer(r"\.package\(([^)]*)\)", text, re.S):
        args = match.group(1)
        local = re.search(r'\bpath\s*:\s*["\']([^"\']+)["\']', args)
        if not local:
            problems.append(f"{display_path}: third-party package dependency")
            continue
        target = (manifest.parent / local.group(1)).resolve()
        try:
            target.relative_to(commercial_root.resolve())
        except ValueError:
            problems.append(f"{display_path}: package path escapes commercial source tree")
            continue
        if not (target / "Package.swift").is_file():
            problems.append(f"{display_path}: local package path has no Package.swift")
    return problems


def vendored_sources():
    """Third-party source files adapted into the commercial tree. Each must carry a
    'Vendored from <repo> @ <rev>' header naming its licence file in commercial/licenses."""
    out = []
    for f in swift_files():
        head = "".join(f.read_text(errors="ignore").splitlines(True)[:4])
        m = re.search(r"Vendored from (\S+) @ (\w+).*?commercial/licenses/([\w.\-]+)", head, re.S)
        if m:
            out.append({"path": str(f.relative_to(ROOT)), "upstream": m.group(1), "revision": m.group(2),
                        "licence_file": m.group(3).rstrip(".")})
    return sorted(out, key=lambda v: v["path"])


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
        if f.name == "Package.swift":
            problems.extend(package_dependency_problems(f, text))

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
    ], "third_party_packages": [], "vendored_sources": vendored_sources()}
    for v in sbom["vendored_sources"]:
        if not (ROOT / "commercial/licenses" / v["licence_file"]).is_file():
            problems.append(f"{v['path']}: missing licence notice {v['licence_file']}")
    if "--no-write" not in sys.argv[1:]:
        sbom_path = ROOT / "commercial/SBOM.json"
        new_text = json.dumps(sbom, indent=2) + "\n"
        if not sbom_path.exists() or sbom_path.read_text(errors="ignore") != new_text:
            sbom_path.write_text(new_text)

    if problems:
        print("PROVENANCE GATE: FAIL"); [print(" -", p) for p in problems]; return 1
    print(f"PROVENANCE GATE: PASS ({sum(1 for _ in swift_files())} Swift files, 0 third-party packages)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
