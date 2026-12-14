# Thozha Commercial Progress Ledger

Updated: 14 December 2026 (branch `codex/commercial-integration`)

## Completed in this batch

1. **Unified structured tool layer (`AgentTools`, `FileTools`, `ComputerToolService`)**:
   - Fixed `AgentToolArguments` Swift 6 `Sendable` warning (`@unchecked Sendable`).
   - Added `AgentToolAnnotations` (read-only vs mutating/destructive classification) and `AgentObservationBudget.budgetedElements` (reporting `omitted_controls`).
   - Fixed `FileToolPolicy.authorize` and `find` to evaluate `deniedComponents` and symlinks relative to each allowed root, preserving strict confinement while supporting test roots.
   - Wired `AgentToolSchemas.computer` and `AgentToolSchemas.files`, `ComputerToolService`, `FileToolPolicy`, `AgentToolCallGuard`, and `DesktopInputLock` serialization + bounded timeouts into `AppModel.onLive` and `LiveSession` tool declarations.
   - Added `AgentToolsTests` (5/5 passing).

2. **Agent execution loop & AX reliability (`ObjectiveEngine`, `AXEnvironment`)**:
   - Added `Observation.truncated` and `ObjectiveEngine.maxDuration` (90 s wall-clock budget).
   - Wired `AgentToolCallGuard` into `ObjectiveEngine.run` to detect repeated failing steps and no-progress loops.
   - Upgraded `ModelPlanner.plan` with lexical top-k relevance ranking against `objective` and explicit `omitted` control notes.
   - Time-bounded `AXEnvironment.walk` (1.2 s deadline + 700-node cap, setting `truncated = true`) and keyed `AXEnvironment.webEnabled` by `(pid, launchDate)` so relaunched Chromium/Electron apps re-enable `AXManualAccessibility`.

3. **Gemini Live transport & tool deduplication (`AppModel`)**:
   - Reset `reconnects = 0` on `.ready`, passed `resumptionHandle` across every reconnect attempt, and switched retry delay to `ProviderHealth.retryDelay`.
   - Added `settledLiveToolIDs` and `cancelledLiveToolIDs` deduplication and cancellation guards so resumed sessions or withdrawn calls never double-execute or send late responses.

4. **Browser extension reliability (`content.js`, `BrowserExtensionEnvironment`)**:
   - Added `OBSERVATION_TTL_MS` (60 s) expiry on `observationToken` in `content.js`.
   - Added bounded `key` support (`Enter`, `Escape`, `Tab`, `ArrowDown`, `ArrowUp`) in `BrowserExtensionEnvironment` and `content.js`, plus scroll-position delta in `stateChanged`.

## Verification results

- `swift test` (full suite): **335/335 passed**, 0 failures.
- `node --test commercial/browser-extension/tests/*.test.js`: **34/34 passed**.
- `python3 commercial/tools/provenance_check.py`: **PASS** (139 Swift files, 0 third-party packages).
- `commercial/tools/build_preview.sh --build-only`: **PASS** (local-signed Preview, no Team ID).
- `commercial/tools/audit_preview_bundle.py`: **PASS** (0 failures, `com.vijayraghavan.thozha.preview`, 1024x1024 icon, required entitlements).

## Remaining / next actions

1. **Authorized live acceptance** (in a non-MDM-blocked or explicitly authorized test window):
   - Reload Dia extension and run live browser `key` + `scroll` + multi-step form + cancellation acceptance on `http://127.0.0.1:18766/`.
   - Run live Gemini + `ThozhaPreview` desktop acceptance (Calculator, Finder, TextEdit, disposable VS Code workspace, concurrent tasks, and human voice English/Tamil/Tanglish with interruptions).
   - Install the clean committed Preview build after preserving rollback when authorized to replace the active session.
2. **Commercial release gates (Gate B)**: Developer ID signing/notarization, production licensing/payment lifecycle, clean-machine migration, and legal/IP clearance remain separate open gates.
