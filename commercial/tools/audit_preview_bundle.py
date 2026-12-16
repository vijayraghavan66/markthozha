#!/usr/bin/env python3
"""Read-only integrity report for a built Preview bundle; not notarization proof.

Runs macOS codesign against the exact bundle supplied. Never launches it, reads
user data, accesses Keychain, or inspects the contents of arbitrary resources.
"""
from __future__ import annotations
import argparse
import base64
import binascii
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

EXPECTED_ID = "com.vijayraghavan.thozha.preview"
REQUIRED_ENTITLEMENTS = {"com.apple.security.device.audio-input", "com.apple.security.automation.apple-events"}
FORBIDDEN_NAMES = {"sandbox.key", "private.key", "license.key"}
DEVELOPMENT_HOME_PATH = re.compile(rb"/(?:Users|home)/[^/\x00\s]+/")


def validate_metadata(plist, entitlements):
    failures = []
    if plist.get("CFBundleIdentifier") != EXPECTED_ID:
        failures.append("Unexpected bundle identifier")
    if plist.get("CFBundleExecutable") != "Thozha Preview":
        failures.append("Unexpected executable name")
    if not isinstance(plist.get("CFBundleVersion"), str) or not plist.get("CFBundleVersion"):
        failures.append("Missing build checkpoint")
    if plist.get("ThozhaEdition") != "preview":
        failures.append("Only sandbox Preview bundles are currently supported")
    if plist.get("CFBundleIconFile") != "Thozha":
        failures.append("Preview bundle does not select the official Thozha icon")
    if plist.get("LSMultipleInstancesProhibited") is not True:
        failures.append("Launch Services is not configured to prevent duplicate app instances")
    if plist.get("LSUIElement") is True:
        failures.append("Main Preview application must have a Dock icon")
    for key in sorted(REQUIRED_ENTITLEMENTS):
        if entitlements.get(key) is not True:
            failures.append(f"Missing entitlement: {key}")
    return failures


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def has_embedded_development_home_path(path):
    try:
        return DEVELOPMENT_HOME_PATH.search(path.read_bytes()) is not None
    except OSError:
        return True


def run(args):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)


def audit(app):
    app = app.absolute()
    result = {"app": str(app), "checks": {}, "warnings": [], "failures": []}
    failures = result["failures"]
    info = app / "Contents/Info.plist"
    executable = app / "Contents/MacOS/Thozha Preview"
    helper = app / "Contents/Helpers/ThozhaPointer"
    icon = app / "Contents/Resources/Thozha.icns"
    public_key = app / "Contents/Resources/license.pub"
    if app.is_symlink() or not app.is_dir():
        failures.append("Application bundle is missing or a symbolic link")
        return result
    try:
        with info.open("rb") as stream:
            metadata = plistlib.load(stream)
        if not isinstance(metadata, dict):
            raise ValueError("not a property list dictionary")
    except (OSError, ValueError, plistlib.InvalidFileException):
        failures.append("Cannot read bundle Info.plist")
        return result
    result["checks"]["identifier"] = metadata.get("CFBundleIdentifier")
    result["checks"]["checkpoint"] = metadata.get("CFBundleVersion")
    result["checks"]["edition"] = metadata.get("ThozhaEdition")
    if str(metadata.get("CFBundleVersion", "")).endswith("-dirty"):
        result["warnings"].append("Build includes tracked changes and is not identified by its checkpoint alone")
    for label, path, executable_required in (("main", executable, True), ("pointer", helper, True), ("license_public_key", public_key, False)):
        if path.is_symlink() or not path.is_file() or (executable_required and not os.access(path, os.X_OK)):
            failures.append(f"Missing, non-executable or symlinked {label}")
        else:
            try:
                result["checks"][label + "_sha256"] = digest(path)
            except OSError:
                failures.append(f"Cannot read {label}")
    for label, path in (("main", executable), ("pointer", helper)):
        if path.is_file() and not path.is_symlink() and has_embedded_development_home_path(path):
            failures.append(f"Absolute user-home development path embedded in {label} executable")
    if executable.is_file() and not executable.is_symlink():
        dependencies = run(["/usr/bin/otool", "-L", str(executable)])
        dependency_text = dependencies.stdout.decode("utf-8", errors="replace")
        result["checks"]["native_dependencies_inspected"] = dependencies.returncode == 0
        if dependencies.returncode:
            failures.append("Cannot inspect main executable dynamic dependencies")
        elif "libthozha_core.dylib" in dependency_text:
            failures.append("Rust core is dynamically linked from outside the application bundle")
    if icon.is_symlink() or not icon.is_file():
        failures.append("Missing, non-file or symbolic-link Thozha Dock icon")
    else:
        try:
            if icon.read_bytes()[:4] != b"icns":
                raise ValueError("not an ICNS file")
            result["checks"]["icon_sha256"] = digest(icon)
            dimensions = run(["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", str(icon)])
            detail = dimensions.stdout.decode("utf-8", errors="replace")
            if dimensions.returncode or "pixelWidth: 1024" not in detail or "pixelHeight: 1024" not in detail:
                raise ValueError("icon does not expose the expected 1024 by 1024 representation")
            result["checks"]["icon_dimensions"] = "1024x1024"
        except (OSError, ValueError):
            failures.append("Invalid or non-high-resolution Thozha Dock icon")
    if public_key.is_file() and not public_key.is_symlink():
        try:
            if public_key.stat().st_size > 1024 or len(base64.b64decode(public_key.read_bytes().strip(), validate=True)) != 32:
                raise ValueError("invalid public key")
        except (OSError, ValueError, binascii.Error):
            failures.append("Invalid sandbox verification public key")
    # This name check is a useful gate, not a guarantee that secrets are absent.
    try:
        for root, dirs, files in os.walk(app, followlinks=False):
            for name in files:
                if name.lower() in FORBIDDEN_NAMES:
                    failures.append("Private-key filename found inside bundle")
    except OSError:
        failures.append("Cannot enumerate bundle")
    verified = run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)])
    result["checks"]["signature_valid"] = verified.returncode == 0
    if verified.returncode:
        failures.append("Deep strict signature verification failed")
    ent = run(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(app)])
    try:
        entitlements = plistlib.loads(ent.stdout) if ent.returncode == 0 else {}
        if not isinstance(entitlements, dict):
            entitlements = {}
    except (ValueError, plistlib.InvalidFileException):
        entitlements = {}
    result["checks"]["required_entitlements"] = {k: entitlements.get(k) is True for k in sorted(REQUIRED_ENTITLEMENTS)}
    failures.extend(validate_metadata(metadata, entitlements))
    detail = run(["/usr/bin/codesign", "-dv", "--verbose=2", str(app)])
    detail_text = detail.stderr.decode("utf-8", errors="replace")
    result["checks"]["signing_authorities"] = [s.removeprefix("Authority=") for s in detail_text.splitlines() if s.startswith("Authority=")]
    result["checks"]["team_identifier"] = next((s.removeprefix("TeamIdentifier=") for s in detail_text.splitlines() if s.startswith("TeamIdentifier=")), "unknown")
    if result["checks"]["team_identifier"] in ("not set", "unknown"):
        result["warnings"].append("No Apple Team ID found; local signing does not establish Developer ID distribution")
    result["warnings"].append("This report does not establish notarization, runtime behavior, legal provenance, or absence of embedded secrets")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to an already built Preview .app")
    args = parser.parse_args()
    report = audit(args.app)
    print(json.dumps(report, indent=2, sort_keys=True))
    return 1 if report["failures"] else 0


if __name__ == "__main__":
    sys.exit(main())
