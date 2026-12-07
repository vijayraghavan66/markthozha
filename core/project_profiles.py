"""Truthful project-generation profile coverage for the current runtime."""
from __future__ import annotations


PROFILES = (
    {
        "id": "react_vite_build",
        "label": "React + TypeScript production build",
        "state": "sandbox_build_with_browser_smoke_when_available",
        "languages": ("react", "typescript", "tsx", "html", "css", "javascript"),
        "verified_steps": (
            "write files", "offline npm ci from the checked-in 56-package lockfile with lifecycle scripts disabled",
            "fixed Vite production build and TypeScript no-emit check in a fresh network-disabled Codex sandbox",
            "zero exit status recorded from the exact verifier command", "candidate source hash unchanged",
            "built dist copied to a project-local artifact directory with a verified output hash",
            "optional headless Chromium smoke acceptance when Playwright and its browser are available"),
        "not_verified": (
            "full WCAG audit and cross-browser compatibility", "external API behavior and persistence",
            "packages outside the pinned React/Vite toolchain", "hard memory cap"),
        "limits": (
            "Requires Node.js 20.19+ or 22.12+, the exact pinned packages already present in the local npm cache, "
            "index.html, src/main.tsx and TSX source. The verifier never reads candidate package scripts or "
            "dependencies, never runs candidate install scripts, and never accesses the network. Vite and "
            "TypeScript run from a fixed trusted command in the Codex workspace-only sandbox. A successful "
            "build is marked built. If the installed Playwright browser starts, a separate headless smoke "
            "pass checks local links, basic interactions, form handlers, labels, and two viewport widths; "
            "external network requests are intercepted. It does not replace full accessibility or browser QA."),
    },
    {
        "id": "static_web",
        "label": "Static website",
        "state": "browser_smoke_supported",
        "languages": ("html", "css", "javascript"),
        "verified_steps": ("write files", "HTML/JSON syntax checks", "loopback static preview",
                           "headless Chromium smoke checks when Playwright and its browser are available"),
        "not_verified": ("full WCAG audit", "cross-browser compatibility", "external APIs and persistence"),
        "limits": ("No package installation, server-side execution, or publishing. Browser checks use a fresh "
                   "headless context and read-only loopback server; external HTTP/WebSocket requests are "
                   "intercepted, but no OS-level network sandbox is applied."),
    },
    {
        "id": "python_source",
        "label": "Python + pytest",
        "state": "candidate_tests_only",
        "languages": ("python",),
        "verified_steps": ("write files", "independent pytest command in a fresh Codex workspace-only sandbox", "zero exit status recorded from the CLI command event", "source hash unchanged after verification"),
        "not_verified": ("whether candidate-authored tests cover the request", "independent behavior acceptance", "dependency installation", "network access", "hard memory cap", "non-macOS sandbox execution"),
        "limits": "Requires candidate test files and pytest in an already-installed runtime. A clean run proves only that the candidate-authored tests passed; it does not establish that they test the requested behavior. The verifier disables candidate conftest/config/plugins, stages the exact source read-only, and uses Codex's workspace-only sandbox with network disabled and resource limits. Missing sandbox, tests, or toolchain leaves the project untested.",
    },
    {
        "id": "node_test",
        "label": "Node.js built-in tests",
        "state": "candidate_tests_only",
        "languages": ("javascript", "node"),
        "verified_steps": ("write files", "independent node --test command in a fresh Codex workspace-only sandbox", "zero exit status recorded from the CLI command event", "source hash unchanged after verification"),
        "not_verified": ("whether candidate-authored tests cover the request", "independent behavior acceptance", "npm dependency installation", "network access", "hard memory cap", "React/framework builds"),
        "limits": "Requires Node.js and built-in node:test files already present in the source tree. A clean run proves only that candidate-authored tests passed; it does not establish that they test the requested behavior. No npm install is run. Uses workspace-only Codex sandbox with network disabled, resource limits, and a Node heap cap.",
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
        lines.append("  Checks performed: " + ", ".join(profile["verified_steps"]) + ".")
        lines.append("  Not verified: " + ", ".join(profile["not_verified"]) + ".")
        lines.append("  Limits: " + profile["limits"])
    return "\n".join(lines)
