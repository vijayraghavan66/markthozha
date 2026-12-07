"""Truthful project-generation profile coverage for the current runtime."""
from __future__ import annotations


PROFILES = (
    {
        "id": "static_web",
        "label": "Static website",
        "state": "previewable",
        "languages": ("html", "css", "javascript"),
        "verified_steps": ("write files", "HTML/JSON syntax checks", "loopback static preview"),
        "not_verified": ("automated browser interactions", "responsive screenshots", "external APIs"),
        "limits": "No package installation, server-side execution, or publishing.",
    },
    {
        "id": "python_source",
        "label": "Python source draft",
        "state": "source_only",
        "languages": ("python",),
        "verified_steps": ("write files", "Python syntax parsing"),
        "not_verified": ("dependency resolution", "program execution", "tests", "resource limits"),
        "limits": "A source draft is not a tested application build.",
    },
    {
        "id": "generic_source_draft",
        "label": "Other source draft",
        "state": "unverified",
        "languages": ("javascript", "typescript", "react", "node", "java", "android", "full-stack"),
        "verified_steps": ("write files in a new approved workspace",),
        "not_verified": ("build", "tests", "dependency installation", "runtime behavior"),
        "limits": "Do not advertise this as a supported build profile.",
    },
)


def describe_profiles() -> str:
    lines = ["Current project-generation profile coverage:"]
    for profile in PROFILES:
        lines.append(f"- {profile['id']} ({profile['label']}) — {profile['state']}.")
        lines.append("  Verified here: " + ", ".join(profile["verified_steps"]) + ".")
        lines.append("  Not verified: " + ", ".join(profile["not_verified"]) + ".")
        lines.append("  Limits: " + profile["limits"])
    return "\n".join(lines)
