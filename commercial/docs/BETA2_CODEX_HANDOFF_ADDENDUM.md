# Beta 2 — Codex handoff addendum (supersedes status claims in BETA2_CODEX_HANDOFF.md)

Branch: `beta2/universal-intelligence` (local only, not pushed)
Baseline tag: `beta1-checkpoint-bd5443d`

| Commit | Content |
|---|---|
| a3107be | Swift Beta 2 core: router, central gate, autonomous loop, visual grounding, modes, strategy memory, supervisor, vendored Freefall/Spacedive |
| c4d8b60 | First handoff docs |
| 97e07ac | Rust shared core `commercial/core-rs` (policy, privacy boundary, routing, path confinement, redaction, concurrency) via C ABI; Beta 2 loop is default in all modes; Beta 1 = explicit compatibility toggle |
| 161f7bf | Shell/MCP/Codex/browser/file engines, offline voice (`OfflineVoice.swift`), offline egress guard, voice pause/correct via `task_control`, local Qwen3.5 grounding (Deixis replacement) |

Development was stopped at the owner's request to limit API spend. Only a compile check was run on 161f7bf.

## Build
```
cd commercial/core-rs && cargo build --release      # must run first; SwiftPM does not track the static lib
cd ../app && swift build
cargo build --release --target x86_64-pc-windows-msvc   # Windows cross-compile of the core (worked at 97e07ac)
commercial/tools/build_preview.sh --build-only        # isolated Preview; no DMG built yet
```
Tests: `swift test --filter Beta2`, `cargo test` in core-rs. At 97e07ac: 13 Rust and all Swift tests passed. Tests were **not** re-run at 161f7bf.

## Status (everything below is unverified unless marked otherwise)
- **Compiles but never run (161f7bf):** shell engine + Rust shell risk classifier, MCP engine, Codex delegate, browser step adapter (wraps the Beta 1 companion), file step runner, offline STT/TTS (Apple on-device), offline egress guard in Gemini/Providers/LiveSession/Reasoning, voice pause/resume/correct/cancel.
- **Tested at 97e07ac, no real-app run:** Rust policy/routing/confinement, symlink-safe path confinement, routing of cloud-mode objectives to Beta 2.
- **Missing:** Android approval bridge to the central gate; Windows platform adapters (only the core compiles for Windows); `BETA2_COMPLETION_MATRIX.md`; development DMG; scheduler concurrency still 2 (the target was 3).
- **Known issues:** Swift 6 `self`-capture warnings in `AppModel+Beta2.swift:145-149`; the Rust static library goes stale unless rebuilt; the Deixis weight licence is unverified, so Qwen3.5 4B (Apache-2.0) is used for local grounding; the Rust crates (serde, regex) must appear in SBOM.json — check this.

## Security-sensitive paths to audit first
`core-rs/src/{policy,paths,shell}.rs`, `ThozhaCore/Beta2/Engines.swift` (shell/MCP/Codex), `FileStepRunner.swift`, `ThozhaAX/Beta2/NativeStepExecutor.swift` (CGEvent posting), egress guard in `OperatingMode.swift`.

## Rollback
`git checkout main`, or `git checkout beta1-checkpoint-bd5443d`. The installed Preview and DMGs in `commercial/release/` were never modified.
