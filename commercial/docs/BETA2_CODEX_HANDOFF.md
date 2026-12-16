# Thozha Beta 2 — Codex handoff

**Status: development candidate. Not release-ready. Not independently verified.**

## Revision
- Branch: `beta2/universal-intelligence` (local only; not pushed; `main` untouched)
- Beta 2 implementation commit: `a3107be` (docs commit follows on the same branch — use `git log -2`)
- Beta 1 baseline: `bd5443d`, tag `beta1-checkpoint-bd5443d`
- Installed app, `commercial/release/` DMGs and rollback bundles: untouched

## Upstream revisions
freefall `6066e577` (MIT) · spacedive `01903331` (MIT) · localdive `adacae51` (Apache-2.0) · MacWork `3e381e7a` (Apache-2.0, not used) · open-skydive `660e0267` (Apache-2.0, not used). See `commercial/THIRD_PARTY_COMPONENTS.md`.

## Implemented capabilities / changed subsystems
See `BETA2_ARCHITECTURE.md` and `BETA2_IMPLEMENTATION_STATUS.md`. Modified Beta 1 files: `ThozhaCore/Setup.swift` (3 optional fields, backward-compatible decode), `ThozhaPreview/AppModel.swift` (Beta2 attach; Hybrid/Offline routing in `startObjective`; pause/resume/cancel for `universal` role), `SetupViews.swift` (new settings section), `Views.swift` (Activity control strip), `tools/provenance_check.py` (vendored-source manifest + licence check).

## Build / test
```
cd commercial/app && swift build
cd commercial/app && swift test                 # 522 tests, 0 failures at a3107be
cd commercial/app && swift test --filter Beta2  # 27 Beta 2 tests
cd commercial && python3 tools/provenance_check.py
cd commercial && python3 -m pytest -q tools/tests
cd commercial && tools/build_preview.sh --build-only
```

## Runtime requirements
macOS on Apple Silicon; Accessibility + Screen Recording for visual engine; Gemini key for Cloud/Hybrid reasoning; for Offline/Hybrid local grounding: Ollama at `127.0.0.1:11434` with `qwen3.5:4b` and `mertkayacs/deixis-4b:q4_k_m` (verify model terms first).

## Known failures
None in automated tests. Feature gaps: `BETA2_KNOWN_LIMITATIONS.md`.

## Security-sensitive paths (audit first)
1. `ThozhaCore/Beta2/ExecutionGate.swift` — approval keys, single-use consumption, emergency stop, privacy boundary.
2. `ThozhaAX/Beta2/NativeStepExecutor.swift` — `visual()` posts real HID events; `FileStepRunner.resolve` path confinement (symlinks are not resolved — audit).
3. `ThozhaAX/ThirdParty/FreefallEventPoster.swift` — synthetic input.
4. `ThozhaCore/Beta2/VisualGrounding.swift` / `LocalRuntime.swift` — loopback enforcement.
5. `ThozhaPreview/AppModel+Beta2.swift` — `approvePending` (registers approval for both origins), global event monitor.
6. `AutonomousLoop.plan/verify` — untrusted-content fencing.

## Acceptance
`BETA2_ACCEPTANCE_MATRIX.md`.

## Packaging
`commercial/tools/build_preview.sh --build-only` produces an unsigned-for-release local bundle in a temp dir. Do not replace the installed Preview or create a DMG/notarize without explicit release authorization.

## Rollback
`git switch main` (or `git checkout beta1-checkpoint-bd5443d`). Existing setup.json files remain readable by Beta 1 (new keys are ignored). Delete `strategies.json` and `activity-log.jsonl` from the Preview data folder to remove Beta 2 data.
