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
        "label": "Python + pytest",
        "state": "sandbox_verifiable_on_macOS",
        "languages": ("python",),
        "verified_steps": ("write files", "independent pytest command in a fresh Codex workspace-only sandbox", "zero exit status recorded from the CLI command event", "source hash unchanged after verification"),
        "not_verified": ("dependency installation", "network access", "hard memory cap", "non-macOS sandbox execution"),
        "limits": "Requires test files and pytest in an already-installed runtime. The independent verifier copies the candidate to a fresh workspace and runs it using Codex's workspace-only sandbox with network disabled, CPU/file-size/open-file/wall-time/output/file-count limits. There is no hard memory cap. Dependencies are never installed. Missing sandbox, tests, or toolchain leaves the project unverified.",
    },
    {
        "id": "node_test",
        "label": "Node.js built-in tests",
        "state": "sandbox_verifiable_on_macOS",
        "languages": ("javascript", "node"),
        "verified_steps": ("write files", "independent node --test command in a fresh Codex workspace-only sandbox", "zero exit status recorded from the CLI command event", "source hash unchanged after verification"),
        "not_verified": ("npm dependency installation", "network access", "hard memory cap", "React/framework builds"),
        "limits": "Requires Node.js and built-in node:test files already present in the source tree. No npm install is run. Uses workspace-only Codex sandbox, network disabled, CPU/file-size/open-file/wall-time/output/file-count caps and a Node heap cap; no OS hard memory cap.",
    },
    {
        "id": "typescript_check",
        "label": "TypeScript compiler check",
        "state": "compiler_check_only",
        "languages": ("typescript",),
        "verified_steps": ("write files", "independent tsc --noEmit command in a fresh Codex workspace-only sandbox", "zero compiler exit status recorded from the CLI command event", "source hash unchanged after verification"),
        "not_verified": ("JavaScript build output", "test execution", "React builds without controlled dependencies", "hard memory cap"),
        "limits": "Requires an existing global TypeScript compiler and tsconfig.json. This is a type-check only, not a built or tested application; no dependencies are installed.",
    },
    {
        "id": "generic_source_draft",
        "label": "Other source draft",
        "state": "unverified",
        "languages": ("react", "java", "android", "full-stack"),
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
