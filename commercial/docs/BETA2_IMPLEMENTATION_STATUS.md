# Thozha Beta 2 — Implementation status

Legend: **Implemented** (code + unit tests) · **Partial** · **Unverified** (built, never run against real apps/models) · **Blocked** · **Unchanged** (Beta 1 path kept).

No item is real-world verified. Codex acceptance has not happened yet.

| Area | Status | Notes |
|---|---|---|
| Recoverable checkpoint | Implemented | tag `beta1-checkpoint-bd5443d`; branch `beta2/universal-intelligence`; installed app and DMGs untouched |
| Upstream research | Implemented | 5 repos cloned to `/tmp/thozha-beta2-research` (outside repo) |
| Source reuse | Implemented | 7 vendored Freefall/Spacedive files, 2 localdive ports — THIRD_PARTY_COMPONENTS.md |
| Execution router | Implemented / Unverified | unit tested; live engine mix not exercised |
| Central gate + activity log + emergency stop | Implemented | unit tested |
| Autonomous loop with verification/fallback/checkpoints | Implemented / Unverified | scripted-double tests only |
| AX engine | Unchanged (reused) | Beta 1 `ComputerToolService` |
| Visual engine (capture → ground → validate → Freefall input) | Unverified | needs Screen Recording + grounder on a real Mac |
| OCR (Apple Vision) | Unverified | used when AX tree is thin |
| Local grounding (Deixis via Ollama) | Unverified | model terms unverified |
| Offline reasoning (Ollama) | Unverified | |
| Offline speech recognition / synthesis | **Blocked / not implemented** | Live voice is cloud-only; Offline mode stops Gemini Live. Apple `Speech`/`AVSpeechSynthesizer` wiring not done |
| Hybrid/Offline privacy boundary | Implemented | unit tested |
| Multi-monitor / Retina mapping | Implemented (vendored) | Freefall tests ported |
| File operations | Implemented / Unverified | home-confined, no overwrite, Trash only |
| Window/app switching, menus, dialogs | Reused | via Beta 1 AX tools |
| Browser DOM in Beta 2 loop | **Partial** | router supports `browserCompanion`; Beta 2 executor hook not wired — browser tasks still use Beta 1 companion path |
| MCP tools engine | **Not implemented** | router slot only; always reported unavailable |
| Shell engine | **Not implemented** in loop | router slot only |
| Codex delegation | Unchanged | Beta 1 coding path; not callable from Beta 2 loop |
| Supervisor: parallel agents, cancel propagation, checkpoints, resource-aware concurrency | Implemented / Unverified | |
| Single input lock across Beta 1 & 2 | Implemented | `InputLease` → `DesktopInputLock` |
| User takeover (mouse / Esc) | Implemented / Unverified | global monitor needs Accessibility/Input Monitoring |
| Pause/resume/cancel/correct UI | Implemented / Unverified | Activity strip |
| Approval flow | Implemented / Unverified | in-app only; Android approver not connected to Beta 2 gate |
| Strategy memory (inspect, retention, delete) | Implemented | Settings › Intelligence mode |
| Voice: interruption of Beta 2 tasks by voice | **Partial** | voice can't yet call `amend`/`pause` on Beta 2 loops (no Live tool added) |
| Full-duplex/VAD/echo cancellation | Unchanged | Beta 1 implementation retained |
| Packaging | Built | `build_preview.sh --build-only` succeeded (unsigned-for-release, local) |
