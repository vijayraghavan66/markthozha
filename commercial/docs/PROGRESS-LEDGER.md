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

- `swift test` (full suite): **336/336 passed**, 0 failures (includes `AgentToolsTests` 6/6 for text & voice `files`/`computer` decoding, call guard, annotations, observation budget, and symlink-safe file policy).
- `node --test commercial/browser-extension/tests/*.test.js`: **34/34 passed**.
- `python3 commercial/tools/provenance_check.py`: **PASS** (139 Swift files, 0 third-party packages).
- `ThozhaAcceptance`:
  - `routing`: 9/10 exact + 1 coding route (including English, Tamil/Tanglish chat & computer).
  - `live`: Gemini Live ready in 320 ms, first audio 949 ms (4.61 s PCM), `delegate` tool call, Tanglish follow-up.
  - `folders`: 8/8 passed with live Finder window verification.
  - `coding` (`THOZHA_USE_CODEX=1`): `build_python` (done, 60 s, 4 sandboxed tests), `fix_bug` (done, 34 s, 1 sandboxed test), `cancel` (cancelled, 17 s, 0 surviving processes).
  - `gemini-plan`: `click:button "Toggle fixture"` resolved in 1248 ms.
  - `browserfetch`: `Example Domain` verified.
  - Note: unsigned `ThozhaAcceptance` binary lacks macOS TCC Accessibility/Automation grants (`axfixture`, `calculator_keypad`, `browser_control` returned TCC denial); TCC grants are scoped to the signed `~/Applications/Thozha Preview.app` bundle.

## Remaining / next actions

1. **Signed-app interactive acceptance** (inside `~/Applications/Thozha Preview.app` with TCC Accessibility/Automation):
   - Exercise interactive Calculator, TextEdit, disposable VS Code workspace, and Dia v0.1.6 extension reload + live fixture tasks.
   - Human voice acceptance (English/Tamil/Tanglish with interruptions) and physical notch/multi-display visual check.
2. **Commercial release gates (Gate B)**: Apple Developer ID signing, notarization, production licensing/payments, and legal/IP clearance remain separate open gates.
