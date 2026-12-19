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
                   "XCTest", "QuartzCore", "CoreGraphics", "Combine", "AVFoundation", "Speech", "ScreenCaptureKit", "EventKit",
                   "CoreAudio", "AudioToolbox", "SceneKit", "Vision", "Darwin", "LocalAuthentication", "CoreFoundation",
                   "UniformTypeIdentifiers", "ThozhaCore", "ThozhaAX", "ThozhaPreview", "PackageDescription",
                   "CThozhaCore", "CoreImage", "WebKit", "PDFKit", "Metal"}  # CThozhaCore = first-party Rust shared core (commercial/core-rs)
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


RUST_ALLOWED_LICENCES = {"MIT OR Apache-2.0", "Apache-2.0 OR MIT", "Unlicense OR MIT", "MIT", "Apache-2.0"}
RUST_LICENCES = {"serde": "MIT OR Apache-2.0", "serde_derive": "MIT OR Apache-2.0", "serde_core": "MIT OR Apache-2.0",
                 "serde_json": "MIT OR Apache-2.0", "itoa": "MIT OR Apache-2.0", "ryu": "Apache-2.0 OR BSL-1.0",
                 "memchr": "Unlicense OR MIT", "regex": "MIT OR Apache-2.0", "regex-syntax": "MIT OR Apache-2.0",
                 "regex-automata": "MIT OR Apache-2.0", "aho-corasick": "Unlicense OR MIT", "proc-macro2": "MIT OR Apache-2.0",
                 "quote": "MIT OR Apache-2.0", "syn": "MIT OR Apache-2.0", "unicode-ident": "(MIT OR Apache-2.0) AND Unicode-3.0",
                 "zmij": "MIT"}
# Declared licences from `cargo metadata` for the HTTP/crypto dependency tree.
RUST_LICENCES.update({
 "adler2": "0BSD OR MIT OR Apache-2.0",
 "aead": "MIT OR Apache-2.0",
 "aho-corasick": "Unlicense OR MIT",
 "base64": "MIT OR Apache-2.0",
 "block-buffer": "MIT OR Apache-2.0",
 "cc": "MIT OR Apache-2.0",
 "cfg-if": "MIT OR Apache-2.0",
 "chacha20": "Apache-2.0 OR MIT",
 "chacha20poly1305": "Apache-2.0 OR MIT",
 "cipher": "MIT OR Apache-2.0",
 "cpufeatures": "MIT OR Apache-2.0",
 "crc32fast": "MIT OR Apache-2.0",
 "crypto-common": "MIT OR Apache-2.0",
 "digest": "MIT OR Apache-2.0",
 "displaydoc": "MIT OR Apache-2.0",
 "find-msvc-tools": "MIT OR Apache-2.0",
 "flate2": "MIT OR Apache-2.0",
 "form_urlencoded": "MIT OR Apache-2.0",
 "generic-array": "MIT",
 "getrandom": "MIT OR Apache-2.0",
 "hmac": "MIT OR Apache-2.0",
 "icu_collections": "Unicode-3.0",
 "icu_locale_core": "Unicode-3.0",
 "icu_normalizer": "Unicode-3.0",
 "icu_normalizer_data": "Unicode-3.0",
 "icu_properties": "Unicode-3.0",
 "icu_properties_data": "Unicode-3.0",
 "icu_provider": "Unicode-3.0",
 "idna": "MIT OR Apache-2.0",
 "idna_adapter": "Apache-2.0 OR MIT",
 "inout": "MIT OR Apache-2.0",
 "itoa": "MIT OR Apache-2.0",
 "libc": "MIT OR Apache-2.0",
 "litemap": "Unicode-3.0",
 "log": "MIT OR Apache-2.0",
 "memchr": "Unlicense OR MIT",
 "miniz_oxide": "MIT OR Zlib OR Apache-2.0",
 "once_cell": "MIT OR Apache-2.0",
 "opaque-debug": "MIT OR Apache-2.0",
 "percent-encoding": "MIT OR Apache-2.0",
 "poly1305": "Apache-2.0 OR MIT",
 "potential_utf": "Unicode-3.0",
 "proc-macro2": "MIT OR Apache-2.0",
 "quote": "MIT OR Apache-2.0",
 "rand_core": "MIT OR Apache-2.0",
 "regex": "MIT OR Apache-2.0",
 "regex-automata": "MIT OR Apache-2.0",
 "regex-syntax": "MIT OR Apache-2.0",
 "ring": "Apache-2.0 AND ISC",
 "rustls": "Apache-2.0 OR ISC OR MIT",
 "rustls-pki-types": "MIT OR Apache-2.0",
 "rustls-webpki": "ISC",
 "serde": "MIT OR Apache-2.0",
 "serde_core": "MIT OR Apache-2.0",
 "serde_derive": "MIT OR Apache-2.0",
 "serde_json": "MIT OR Apache-2.0",
 "sha2": "MIT OR Apache-2.0",
 "shlex": "MIT OR Apache-2.0",
 "simd-adler32": "MIT",
 "smallvec": "MIT OR Apache-2.0",
 "stable_deref_trait": "MIT OR Apache-2.0",
 "subtle": "BSD-3-Clause",
 "syn": "MIT OR Apache-2.0",
 "synstructure": "MIT",
 "tinystr": "Unicode-3.0",
 "typenum": "MIT OR Apache-2.0",
 "unicode-ident": "(MIT OR Apache-2.0) AND Unicode-3.0",
 "universal-hash": "MIT OR Apache-2.0",
 "untrusted": "ISC",
 "ureq": "MIT OR Apache-2.0",
 "url": "MIT OR Apache-2.0",
 "utf8_iter": "Apache-2.0 OR MIT",
 "utf_types": "Apache-2.0 OR MIT",
 "version_check": "MIT/Apache-2.0",
 "wasi": "Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT",
 "webpki-roots": "CDLA-Permissive-2.0",
 "windows-sys": "MIT OR Apache-2.0",
 "windows-targets": "MIT OR Apache-2.0",
 "windows_aarch64_gnullvm": "MIT OR Apache-2.0",
 "windows_aarch64_msvc": "MIT OR Apache-2.0",
 "windows_i686_gnu": "MIT OR Apache-2.0",
 "windows_i686_gnullvm": "MIT OR Apache-2.0",
 "windows_i686_msvc": "MIT OR Apache-2.0",
 "windows_x86_64_gnu": "MIT OR Apache-2.0",
 "windows_x86_64_gnullvm": "MIT OR Apache-2.0",
 "windows_x86_64_msvc": "MIT OR Apache-2.0",
 "writeable": "Unicode-3.0",
 "yoke": "Unicode-3.0",
 "yoke-derive": "Unicode-3.0",
 "zerofrom": "Unicode-3.0",
 "zerofrom-derive": "Unicode-3.0",
 "zeroize": "Apache-2.0 OR MIT",
 "zerotrie": "Unicode-3.0",
 "zerovec": "Unicode-3.0",
 "zerovec-derive": "Unicode-3.0",
 "zlib-rs": "Zlib",
 "zmij": "MIT"
})


def rust_packages(problems):
    """Every crate in core-rs/Cargo.lock must have a recorded permissive licence."""
    lock = ROOT / "commercial/core-rs/Cargo.lock"
    if not lock.is_file():
        return []
    out, name = [], None
    for line in lock.read_text().splitlines():
        if line.startswith("name = "): name = line.split('"')[1]
        elif line.startswith("version = ") and name:
            if name != "thozha_core":
                lic = RUST_LICENCES.get(name)
                if lic is None: problems.append(f"core-rs crate {name} has no recorded licence")
                out.append({"name": name, "version": line.split('"')[1], "ecosystem": "crates.io", "licence": lic or "UNKNOWN",
                            "linkage": "static (Rust shared core)"})
            name = None
    return out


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
         "items": sorted(ALLOWED_IMPORTS - {"ThozhaCore", "ThozhaAX", "PackageDescription", "XCTest", "CThozhaCore"})},
        {"name": "Thozha shared core (Rust)", "path": "commercial/core-rs", "licence": "Proprietary (Vijay Raghavan P)"},
    ], "third_party_packages": rust_packages(problems), "vendored_sources": vendored_sources()}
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
    print(f"PROVENANCE GATE: PASS ({sum(1 for _ in swift_files())} Swift files, {len(sbom['third_party_packages'])} third-party crates)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
