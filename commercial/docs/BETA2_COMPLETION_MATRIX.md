# Beta 2 Completion Matrix

Branch `beta2/universal-intelligence`. Implementation status (IMPL) is kept separate from testing status (TEST).
Every TEST entry is **UNVERIFIED (runtime)** until Codex runs it. Nothing in this table has had real-app functional acceptance.
GREEN requires both columns, so as of this commit **no feature is GREEN**.

IMPL: DONE = code exists and production routes reach it · PARTIAL = exists, gaps noted · MISSING.
TEST: UNIT = unit tests exist (last full run at 97e07ac) · BUILD = compiles only · NONE.

| Feature | IMPL | Production route | TEST | Status | Notes |
|---|---|---|---|---|---|
| Shared Rust core (policy, routing, paths, redaction, shell risk, concurrency) | DONE | Linked into ThozhaCore via `SharedCore` | UNIT (Rust 13 + Swift bridge) | YELLOW | Windows MSVC cross-compile at 97e07ac only |
| Central authorization gate | DONE | All Beta 2 engines → `ExecutionGate` | UNIT | YELLOW | Codex: audit for bypass |
| Execution router + fallback | DONE | `AutonomousLoop` | UNIT | YELLOW | |
| Autonomous loop / verify / recover / checkpoints | DONE | All modes default to Beta 2; Beta 1 is opt-in | UNIT | YELLOW | |
| Native AX control, input, Freefall posting | DONE | `NativeStepExecutor` | BUILD | YELLOW | |
| Visual grounding (Gemini / local Qwen3.5 4B) + OCR | DONE | grounders | BUILD | YELLOW | Deixis weights' licence unverified, so not the default |
| File ops + symlink/traversal confinement | DONE | Rust `paths.rs` final gate | UNIT | YELLOW | |
| Shell engine | DONE | Rust risk classification → gate | BUILD | YELLOW | |
| MCP engine | DONE | stdio client | BUILD | YELLOW | |
| Codex delegation | DONE | `codexDelegate` | BUILD | YELLOW | |
| Browser execution | DONE | wraps existing companion broker | BUILD | YELLOW | Only used when the companion is connected |
| Voice pause/resume/correct/cancel | DONE | `task_control` tool → loops | BUILD | YELLOW | |
| Offline STT/TTS (Apple on-device) | DONE | startVoice/stopVoice in Offline mode | BUILD | YELLOW | |
| Offline egress guard | DONE | transport chokepoints | BUILD | YELLOW | |
| Cloud / Hybrid / Offline modes | DONE | Settings › Intelligence | UNIT | YELLOW | |
| Background agents (3 when resources permit) | DONE | `AgentSupervisor` ← Rust `recommended_concurrency` (16 GB, ≥6 GB free, cool → 3) | UNIT | YELLOW | |
| Shared foreground input lock | DONE | delegates to Beta 1 `DesktopInputLock` | UNIT | YELLOW | |
| Emergency stop / user takeover | DONE | ⌘⇧. ; Esc/mouse → pause | BUILD | YELLOW | |
| Strategy/failure/correction memory | DONE | `StrategyMemory` | UNIT | YELLOW | |
| Live progress UI | DONE | Activity strip | BUILD | YELLOW | |
| In-app approval (approve/deny pending action) | DONE | `approvePending`/`denyPending` | BUILD | YELLOW | |
| **Android approvals** | **MISSING** | none | NONE | **RED** | Commercial app has no phone pairing/approval channel. Needs a new authenticated relay; Personal `phonegate.py` may not be imported. The gate hook `approveOnce` is ready. |
| Windows platform adapters | MISSING (out of scope this milestone) | — | — | RED (deferred) | Only the core is portable |

## Changes in this milestone
- Swift 6 `self`-capture warnings in `AppModel+Beta2.swift` fixed (gate/strategies captured before the work closure).
- `tools/build_core.sh`: rebuilds the Rust core and deletes any Swift product older than `libthozha_core.a`, so a stale core can't be linked. `build_preview.sh` uses it.
- SBOM and `THIRD_PARTY_COMPONENTS.md` now list the Rust crates.
- 3-agent concurrency was already implemented in the core (verified by source review; no change needed).
- Dev DMG: `commercial/release/beta2-dev/` (untracked, not installed).

## Windows + shared-core update (commit after 14fa3e7)

| Item | Implementation | Testing |
|---|---|---|
| Windows WPF app (`commercial/windows/Thozha.Windows`) — chat, floating pill, agents, activity, memory/privacy, settings, onboarding, tray, hotkeys, approval dialog | IMPLEMENTED (source) | UNVERIFIED — never compiled |
| Windows adapters: UI Automation, GDI capture + Windows OCR, SendInput + takeover hooks, WASAPI, window/app/file/process, DPAPI, startup | IMPLEMENTED (source) | UNVERIFIED |
| Windows Graphics Capture (WGC) | MISSING (GDI used) | — |
| Windows browser DOM companion | MISSING (URL open + UIA/visual only) | — |
| Gemini Live on Windows (WebSocket, barge-in, voice control via core) | IMPLEMENTED (source) | UNVERIFIED |
| Offline voice on Windows (System.Speech) | IMPLEMENTED (source) | UNVERIFIED |
| Installer (`installer/thozha.iss`), `build.ps1`, CI workflow | IMPLEMENTED | UNVERIFIED — Thozha-Beta2-Setup.exe NOT built |
| macOS `Thozha-Beta2.dmg` (`release/beta2-dev/`) | BUILT | UNVERIFIED |
| Android companion | DEFERRED to 2.1 | — |
