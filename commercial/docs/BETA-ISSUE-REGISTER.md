# Thozha Commercial beta issue register

Updated: 15 December 2026 · Branch `codex/commercial-integration` · Audit baseline `f76aae2`; latest verified commit/runtime recorded below

This register consolidates the read-only audit and live checks in this session. It distinguishes confirmed source/runtime defects from capability gaps, untested behavior, and external gates. Credential values are never included. The running Preview and the user's data are preserved; the existing development credential file is owner-only and remains untouched.

## Freebuff independent audit reconciliation — 15 December 2026

| Finding | Status | Correction / evidence |
|---|---|---|
| AUD-01 PTT authorization lost at key-up | **Verified** | Turn-scoped 90-second PTT latch survives key release; expiry/finish clears it. `AgentToolsTests` covers release, expiration and later unauthorized turns. |
| AUD-02 wake transcript lost after first tool | **Verified** | Separate per-turn transcript snapshot survives `flushTurn`; reset on completion/interruption. Multi-tool authorization regression passes. |
| AUD-03 false typing success | **Verified** | `ComputerToolService` requires a changed value on the requested/focused target; tests reject pre-existing text elsewhere. |
| AUD-04 duplicate click | **Verified** | Pointer fallback is skipped after accepted AXPress; focused regression confirms accepted press cannot trigger fallback. |
| AUD-05 numeric substring false proof | **Verified** | Numeric verification uses exact token boundaries, including decimals/grouping; `1`/`17` do not match `1702`, while a standalone `408` in surrounding prose still matches. `VerificationTests` 9/9 pass. |
| AUD-06 wait spends another planner call | **Verified** | Wait refreshes observation and continues the current plan batch; `PlannerRobustnessTests.testWaitRefreshesObservationAndContinuesSamePlanBatch` passes with one planner call. |
| AUD-07 partial streamed reply survives provider failure | **Verified** | `send()` now shares `recordRoutingFailure` with the installed-app `--selftest stream-failure` injection. It starts with partial text, routes a synthetic 429 failure, and verifies the partial text is cleared and error is surfaced; provider requests 0. |
| AUD-08 unreachable postcondition branch | **Verified not a defect** | The earlier `!deterministicKeypad` guard intentionally lets the deterministic-keypad terminal branch handle the final miss. No code change needed. |
| AUD-09 deduplication set clears wholesale | **Verified** | Replaced whole-set reset with a FIFO cache (512 IDs) that evicts only the oldest ID. `VoiceReliabilityTests.testToolCallDeduplicationCacheEvictsOldestWithoutClearingRecentIDs` passes. |
| AUD-10 rate-limit status uses default model/fallback | **Verified** | `ObjectiveEngine.providerAvailability` now derives provider/model candidates from the actual `ModelPlanner` / `TieredPlanner`, including the selected fallback path. Voice delegate preflight uses the same configured planner. `PlannerRobustnessTests.testCooldownAdviceUsesConfiguredGeminiModelAndFallbackToggle` proves the selected model's synthetic daily cooldown is reported when fallback is off and that enabled fallback reports availability. No network request. |
| AUD-11 ambient speaker can pause listening | **Verified** | Pause directives are language/mode/assistant-addressed; third-party names cannot pause wake-word mode. `AgentToolsTests` and `sim-reliability` cover synthetic cases. |
| AUD-12 trace writes block caller on serial queue | **Verified** | Trace mutations enqueue ordered snapshots on the existing serial persistence queue rather than synchronously waiting. Eventual ordered persistence test passes; full suite 376/376. |
| AUD-13 repeated `Observation.facts` construction | **Verified** | `Observation` now memoizes its fact set behind a thread-safe per-value cache and resets it on relevant property mutation. A 700-control regression proves repeated checks reuse one build and mutating a copy does not poison the original. |
| AUD-14 selected audio output may be unavailable before graph starts | **Verified for playback-only setup; microphone session remains open** | Playback nodes are attached/connected and the engine graph is prepared before output AudioUnit device selection. The isolated installed-app hardware test selected an available non-default output, started/stopped the playback-only graph, scheduled zero buffers, opened no mic, and made zero provider requests. Full duplex and voice capture still require Vijay. |
| AUD-15 shared AX reference cache | **Verified fail-closed interleave; no misdirected action** | Observation-scoped IDs and PID checks reject stale targets after a later observation replaces the single slot; `AgentToolsTests.testAXReferenceCacheInterleavingRejectsStaleTargetInsteadOfReturningAnotherObservation` returns nil for the old ID. Mutating tasks use shared `DesktopInputLock` exclusivity/wait/cancellation. No concurrent device interaction was run. |
| AUD-16 user-visible results corrupted by diagnostic redaction | **Verified** | User-facing sanitizer preserves ordinary email/order identifiers while diagnostics keep broad redaction. Diagnostics and persistence tests pass. |
| T-01…T-04 audit test-quality gaps | **Partially verified** | Negative regressions cover PTT, wake multi-tools, type/click, numbers, wait, bounded dedupe, AX cache interleaving, redaction, trace persistence, configured cooldown, cached facts, visual recovery safety, and mid-wait cancellation. AppModel stream cleanup has an installed-app injected failure test. Direct tool-action coverage for click/key/menu/scroll/drag/focus and singleton isolation remain open. |

Focused verification on 15 December: native privacy tests **8/8**, `AgentToolsTests` **14/14**, visual recovery/planner tests **19/19**, and the integrated Swift suite **376/376**. The browser companion passed **35/35 Node + 4/4 local fixture** and Manifest V3 validation. Runtime `sim-reliability` passed **6/6**, stream-failure injection passed, and playback-only setup on a non-default output passed; all made zero provider requests, and these runtime checks made zero desktop actions/microphone access.

## Open implementation issues

### TOOL-001 — `computer.wait` did not observe cancellation after starting

- **Severity / status:** P2 · Fixed and verified
- **Affected capability:** Cancellation of long-running native computer objectives
- **Reproduction:** `ComputerToolService.wait` awaited one bounded sleep then returned success without checking cancellation arriving during that sleep.
- **Root cause:** The wait action had no cancellation-aware polling loop.
- **Files:** `commercial/app/Sources/ThozhaAX/ComputerToolService.swift`, `commercial/app/Tests/ThozhaCoreTests/AgentToolsTests.swift`.
- **Correction:** The wait now sleeps in at most 100 ms intervals, returns `cancelled` on the service cancellation signal or task cancellation, and only reports completion after the deadline and a final cancellation check.
- **Acceptance:** Direct service-level `AgentToolsTests.testComputerWaitStopsPromptlyWhenCancelledAfterStarting` passes; focused `AgentToolsTests` passes **15/15** and the integrated Swift suite passes **378/378**. Official `7e400ea` build provenance and bundle audit pass; offline smoke and isolated permission/visual fixtures pass with zero provider requests.

### CRED-001 — Isolated Preview initially missed the existing development Gemini key

- **Severity / status:** P1 · Resolved for authorized Preview use; paid-tier inference remains blocked
- **Affected capability:** Gemini reasoning and Live voice
- **Reproduction:** A disposable `THOZHA_PREVIEW_HOME` without a separate development credential directory made the opt-in backend look in the temporary profile and report no key.
- **Expected / actual:** Preserve the existing authorized credential and use it for isolated Preview acceptance without copying or exposing its value. Commercial/production builds must use Keychain.
- **Root cause:** The explicit development backend reads `<AppPaths.root>/credentials.dev.json`; the isolated data root separated it from the existing development store. The user's Preview opt-in is persisted; commercial edition still rejects this backend.
- **Evidence:** The existing file is regular/user-owned mode 0600 under a mode 0700 directory and contains nested `credentials.gemini`; the user-provided settings screenshot showed `Verified` and `Connected — stored in the development credential file`. The current app's saved-key validation returned success via a model-catalog request with no generation. No value was printed or copied.
- **Files:** `commercial/app/Sources/ThozhaCore/DevelopmentSecretStore.swift`, `Keychain.swift`, `commercial/app/Sources/ThozhaPreview/AppModel.swift`, `SetupViews.swift`.
- **Correction:** Added `THOZHA_DEV_CREDENTIALS_HOME`, honored only with explicit Preview development-store opt-in, so disposable task data can remain under `/tmp` while the credential is read in place. Added a non-generation “Verify saved key” action. Default/production remains Keychain-backed; commercial edition refuses development mode. The optional Keychain copy path is non-overwriting and retains the source file.
- **Dependencies:** Keychain item availability and any macOS access approval.
- **Acceptance:** Backend-selection and non-overwrite tests pass. The app validated the saved key via the model catalog; no generation was sent. A non-overwriting copy attempt reported an existing Keychain item and left it unchanged; the source file was retained. Free-tier/billing status remains unknown, so inference is not attempted.

### CRED-002 — Keychain replacement deletes the old item before adding the new one

- **Severity / status:** P1 · Source fix implemented; focused and full regression suites pass
- **Affected capability:** Credential saves and development-to-Keychain migration
- **Reproduction:** `KeychainStore.set` calls `delete` then `SecItemAdd`; an add failure leaves no old credential. The migration calls this method unconditionally, so it also replaces a distinct existing Keychain value.
- **Expected / actual:** A failed save preserves the prior credential; migration refuses to overwrite an existing account. Current implementation can lose or replace the prior item.
- **Root cause:** Delete-and-add is used instead of an atomic update or insert-if-absent operation.
- **Files:** `commercial/app/Sources/ThozhaCore/Keychain.swift`, `AppModel.swift`, `CredentialCacheTests.swift`.
- **Correction:** `KeychainStore.set` now uses `SecItemUpdate` with add-on-not-found for explicit user replacement, plus a separate `insertIfAbsent` operation for migration. The development-to-Keychain action reports existing entries unchanged and retains the source file.
- **Dependencies:** macOS Keychain authorization for the installed Preview signing identity.
- **Acceptance:** `CredentialCacheTests.testKeychainInsertIfAbsentDoesNotOverwriteExistingItem` proves duplicate accounts retain their original bytes. Existing round-trip test verifies explicit replacement. Full Swift suite passed 357/357. Live Keychain mode still reports no configured value although migration found an existing item; diagnose without replacing that item.

### BROW-001 — Dia browser acceptance task currently rejects the no-key local fixture fast path

- **Severity / status:** P1 · Deterministic fixture open/cancel verified live; provider-driven DOM actions remain externally blocked
- **Affected capability:** Paired Dia tasks on the disposable localhost fixture
- **Reproduction:** `ThozhaAcceptance acceptance-run 'Open http://127.0.0.1:18766/ in a new tab'` returned the generic acceptance-request error while diagnostics showed no Gemini key.
- **Expected / actual:** An explicitly authorized, exact-origin local fixture tab open should use the deterministic `tabs.create` path without model generation. The acceptance fixture disabled the direct-URL path, then required Gemini before queuing a task.
- **Root cause:** `startBrowserExtension` sets `directURL = nil` for every `acceptanceFixture` and checks for a Gemini key before task creation.
- **Files:** `commercial/app/Sources/ThozhaPreview/AppModel.swift`, `BrowserExtensionEnvironment.swift`, `ThozhaAcceptance/BrowserAcceptanceClient.swift`.
- **Correction:** Only allow deterministic new-tab creation for credential-free HTTP on `127.0.0.1:18766`; allow acceptance tasks deliberately paused before their first action without a provider.
- **Dependencies:** Dia Native Messaging host must point to the same isolated socket as Preview; localhost fixture server must be running.
- **Acceptance:** Dia v0.1.6 reported paired/connected and polls advanced. An app-originated exact-origin `openTab` task reached `done`; independent fixture state remained unchanged. A paused task reached terminal `cancelled` before any page action. After fixture testing the original host manifest was restored byte-for-byte and the server/wrapper were stopped. Gemini-driven click/form/multi-step outcomes remain unrun because no-charge inference eligibility is unknown and paid requests are prohibited.

### AX-001 — Cold Calculator launch exceeded the old readiness gate

- **Severity / status:** P2 · Cold-launch readiness fix verified; Calculator mutation safely skipped
- **Affected capability:** Native Accessibility application startup
- **Reproduction:** `ThozhaAcceptance axfixture` could launch Calculator but reported its window unreadable after the old 8-second gate. A fresh production AX fixture successfully typed, saved, independently verified, and closed a disposable TextEdit document.
- **Expected / actual:** Wait for the current process's AX window tree; the prior gate trusted a stale `NSRunningApplication.isFinishedLaunching` snapshot.
- **Root cause:** Readiness checked a stale launch object and required its finished flag even when the process's current AX tree became usable.
- **Files:** `commercial/app/Sources/ThozhaAX/AXEnvironment.swift`, `commercial/app/Sources/ThozhaAcceptance/main.swift`.
- **Correction:** Poll a fresh process object and actual AX windows for up to 15 seconds. The acceptance fixture skips Calculator when its restored display is nonzero and terminates only a test-launched process.
- **Dependencies:** Calculator currently restores the user's nonzero `24 × 17 = 408` display; the acceptance fixture must not change that shared state.
- **Acceptance:** The updated production AX harness opened and observed Calculator's restored nonzero state, then skipped without modifying it. It typed and saved a disposable TextEdit file, independently verified its bytes, closed the fixture window, and removed the file. Native privacy tests remain a separate gate from browser-extension privacy tests.

## Audit findings requiring policy or broader acceptance

### INT-001 — Multi-step native objectives do not use visual grounding as a recovery source

- **Severity / status:** P2 · Visual recovery implemented; real capture/provider acceptance blocked externally
- **Affected capability:** Unfamiliar native applications with AX-hidden controls
- **Reproduction:** Before this correction, a step with an AX-missing press/click target was recorded as not found and replanned; only the separate single-control tool had a visual fallback.
- **Expected / actual:** The engine should use AX first and then a bounded visual fallback when the user's objective authorizes the target and Screen Recording/provider capability is available. The shared recovery hook now does this; no live visual request was sent.
- **Root cause:** `ObjectiveEngine` had no application-provided recovery hook for an AX-missing step.
- **Files:** `ThozhaCore/Objective.swift`, `ThozhaPreview/AppModel.swift`, `AppModel+Click.swift`, `AppModel+Vision.swift`.
- **Correction:** `ObjectiveEngine` now exposes an optional, bounded visual-recovery hook for AX-missing press/click targets. The Preview wires it to the existing single-control Gemini grounding path: app-window-only capture, explicit target authorization, sensitive-app/page exclusions, consequential approval, hit testing and window/content freshness checks, a three-recovery task cap, and independent fresh postcondition. A dispatched action without proof becomes unverified and is never replayed.
- **Dependencies:** Installed candidate `a3bab27` reports Screen Recording granted and Accessibility trusted; microphone is not authorized. A Gemini inference tier explicitly confirmed to permit no-charge vision is still required; paid requests are prohibited for this acceptance.
- **Acceptance:** Planner tests exercise successful AX-miss recovery, failed proof/no replay, cancellation after dispatch, per-task request bounds and approval denial before capture using a fake callback. Installed `permission-probe` reports Screen Recording granted, Accessibility trusted, microphone not authorized, and provider requests 0. A new self-test will capture/OCR only a disposable Thozha-owned fixture locally; no Gemini request. Real AX-hidden control recovery remains unverified until no-charge Gemini vision can be exercised on a disposable fixture.

### VOICE-001 — Multilingual stop/pause recognition

- **Severity / status:** Verified in synthetic fixtures; human voice acceptance remains in HUM-001
- **Affected capability:** Tamil/Tanglish wake-word, pause and stay-quiet behavior
- **Root cause / correction:** Deterministic command matching now includes reviewed Tamil/Tanglish phrases, while wake/PTT authorization still gates execution and third-party names cannot silence wake-word mode.
- **Files:** `AmbientSpeechFilter.swift`, `AppModel.swift`, `AgentToolsTests.swift`.
- **Acceptance:** Synthetic Tamil (`அமைதியா இரு`) and Tanglish (`summa iru`, `kekaadhe`) commands are recognized; ambient phrasing and third-party addressees remain blocked. Full-duplex microphone pronunciation/ASR is separate and requires Vijay.

### PRIV-001 — Saved memory is intentionally shared unless marked local-only

- **Severity / status:** Verified not a defect
- **Affected capability:** Provider memory context
- **Source evidence:** The Memory UI says saved context is shared across chats and labels local-only records as excluded from provider memory. `sourceConversation` records provenance; it does not define a hidden per-chat access boundary.
- **Correction:** No code change. Preserve the explicit local-only/sensitive filter and reviewed edits.
- **Acceptance:** `ReviewedMemoryTests.testAutomaticSupersedingCannotBroadenLocalOnlyMemory` and `testContextQueryOmitsUnrelatedFactsAndBoundsMemory` verify local-only exclusion and query relevance. Existing global-memory behavior is disclosed in the UI.

### PRIV-002 — Browser sensitive-domain matching used substrings

- **Severity / status:** P2 · Verified correction; no disclosure reproduced
- **Affected capability:** Browser observation availability
- **Reproduction:** Native `BrowserPrivacyPolicy` tests raw URL/title text with substring matching; an innocent host/title containing a token such as `bank` can be blocked, and user exclusions can match a suffix-like string.
- **Expected / actual:** Sensitive hosts and user exclusions match the exact host or a subdomain boundary; explicit title phrases remain separate rules.
- **Root cause:** Domain rules and title markers were mixed in raw URL/title substring checks.
- **Files:** `BrowserPrivacyPolicy.swift`, `commercial/browser-extension/src/protocol.js`, corresponding tests.
- **Correction:** Native and extension policies now parse HTTP(S) hosts, match host-label/domain boundaries, and treat title phrases separately. Malformed/non-web URLs fail closed; the exact local fixture exception remains.
- **Dependencies:** None.
- **Acceptance:** Native `ObservationPrivacyTests` 8/8 and extension `npm test` 35/35 Node + 4/4 fixture pass. Tests cover sensitive subdomains, lookalike hosts/title phrases, user-exclusion boundaries, and sensitive-site rejection before observation/injection.

### DIAG-001 — Regex redaction cannot guarantee removal of arbitrary personal text

- **Severity / status:** P2 · Export boundary verified; opt-in local trace text remains redacted and bounded
- **Affected capability:** Opt-in detailed execution traces and support export
- **Reproduction:** Diagnostic redaction applies patterns and bounds; arbitrary personal data formats can fall outside known patterns.
- **Expected / actual:** Exports should contain only fields explicitly approved for support. Regex redaction is not a proof that arbitrary PII is absent.
- **Root cause:** Detailed trace capture stores text then sanitizes by known patterns.
- **Files:** `ExecutionDiagnostics.swift`, diagnostics UI and tests.
- **Correction:** Sanitized support export is an explicit field allowlist that excludes instruction, target, application/window names and event detail regardless of redaction. Detailed local capture remains off by default, bounded, and described as local storage in Settings.
- **Dependencies:** Support-data requirements.
- **Acceptance:** `ExecutionDiagnosticsTests` proves an arbitrary non-pattern personal phrase present in a detailed local trace does not appear in the exported artifact; 7/7 focused tests and 377/377 full Swift tests pass. This verifies the export boundary, not that regex redaction removes all personal text from the explicitly enabled local trace store.

### BROW-002 — Firefox and Safari are not packaged/registered by this companion

- **Severity / status:** P2 · Confirmed support gap; native Accessibility remains separate
- **Affected capability:** Browser extension integration
- **Reproduction:** Current manifest/registration targets Chromium/Chrome and Dia. No Firefox registrar or Safari Web Extension app target is present.
- **Expected / actual:** Browser acceptance is scoped to supported browser integrations. Native Accessibility remains available for supported native apps regardless of browser extension support.
- **Root cause:** No Firefox/Safari extension package or native host registration integration exists.
- **Files:** `commercial/browser-extension/manifest.json`, `commercial/native-messaging/*`, package/build configuration.
- **Correction:** Keep unsupported browser claims out of acceptance until dedicated packages/registrations exist; continue testing native AX separately.
- **Dependencies:** Browser platform packaging and vendor API compatibility.
- **Acceptance:** The native Firefox AX fixture now uses a disposable profile and only a local `file://` page, refuses to run if another Firefox instance exists, and isolates external HTTP through a non-listening loopback proxy. Firefox 161 displayed its first-run Terms of Use dialog; the test safely reports `skipped` without accepting terms or clicking UI. Native Firefox AX acceptance therefore remains unverified pending the user's consent. Safari has no established isolated profile path and was not opened.

## External and human acceptance gates

### EXT-001 — Paid-tier/provider billing status is unknown

- **Severity / status:** P1 · External constraint
- **Affected capability:** Real Gemini reasoning and Live acceptance
- **Evidence:** The authorized runtime currently has no Keychain Gemini item; the dev JSON contains a Gemini account name. No generation request has been made. Google billing-tier eligibility cannot be inferred from key presence or model-list success.
- **Expected / actual:** Real production-pipeline acceptance can run only under a confirmed no-charge/free-tier project or with explicit authorization for a capped paid request. Paid API usage is currently prohibited.
- **Correction:** Restore the key to Keychain without overwrite, run only non-generation model validation, and request no inference until project billing/quota is known to be free and available.
- **Acceptance:** Authenticated provider check; then disposable-fixture objective, outcome verification, follow-up, retry and cancellation with token/cost logs.

### EXT-002 — Developer ID signing/notarization credentials are unavailable

- **Severity / status:** P1 · External Apple requirement
- **Affected capability:** Gatekeeper-accepted final DMG
- **Evidence:** f76 Preview is locally signed with no Team ID; prior local DMG was rejected by `spctl`.
- **Expected / actual:** A distributable DMG must pass Developer ID signing, Apple notarization/stapling, Gatekeeper on a clean machine, and fresh-profile install.
- **Correction:** Use the prepared fail-closed official pipeline when authorized Apple credentials are supplied. Do not bypass Gatekeeper.
- **Acceptance:** Apple Accepted ticket, stapled/validated DMG, clean-machine `spctl` accepted, checksum and bundle audit.

### HUM-001 — Microphone permission and live human voice require Vijay

- **Severity / status:** P2 · Human participation required
- **Affected capability:** Real Gemini Live speech, wake word, interruptions, ambient-speech rejection
- **Evidence:** Fresh profile reports microphone off/not requested. Synthetic transport/audio tests do not verify device capture or pronunciation.
- **Expected / actual:** Use synthetic fixtures for event/gate behavior; use microphone only after Vijay grants the app permission and is present for spoken acceptance.
- **Correction:** Do not request or grant the microphone in unattended work.
- **Acceptance:** Vijay starts a controlled session and performs English/Tamil/Tanglish, wake/PTT, ambient speech and interruption cases; confirm capture stops and data is not persisted.

## External environment snapshot for this audit

- Latest installed Preview: f76aae2, launched from `/Users/vijay-25589/Applications/Thozha Preview.app`; prior installed bundles f39c7aa and a91c1a1 remain as separate rollbacks.
- Latest Source/Preview's code edition is Preview; `devCredentialStore` preference is unset and `THOZHA_DEV_CREDENTIALS` is not enabled by the normal launch.
- Verified development file metadata: regular user-owned `credentials.dev.json`, mode 0600 under mode 0700 parent; nested account-name list contains `gemini`. No value was printed/read into output, changed, or deleted.
- Dia is enabled and paired (extension v0.1.6), with the exact-ID host manifest in the previously runtime-confirmed user-scoped NativeMessagingHosts directory. The current acceptance wrapper points only to `/tmp/thozha-live-acceptance-a91c1a1`; restore the original manifest after fixture testing.
- Existing `commercial/.build/` is untracked and must be preserved. No DMG was built during this audit cycle.

## Current runtime snapshot — 15 December 2026

- Latest pushed commit and installed/running Preview: `27390ea`. Installed bundle audit passed; main SHA-256 `0e47b45dbbf3bf3f92f7633f86bbf08c6f8384224ed5b517bb6efe56d0faa448`; Pointer SHA-256 `af3353953c55206a6c7d1a59f55e9612e162424feb00c8ec7341127499312c6f`. The process runs from `~/Applications/Thozha Preview.app` with `--no-auto-listen`. Rollback `~/Applications/Thozha Preview.rollback-9fcf2dd-before-27390ea.app` independently audits as 9fcf2dd.
- Newer source changes are currently uncommitted and not yet built/installed. Their integrated tests pass: Swift **370/370**; browser companion **35/35 Node + 4/4 fixture**; Manifest V3 validation passes. The next build must preserve installed 27390ea as rollback.
- Dia host manifest was restored byte-for-byte to its saved original with the official scripts; the temporary wrapper was removed and the localhost fixture server is stopped. Dia's previous isolated openTab/cancel/reconnect evidence remains from the earlier acceptance batch.
- Gemini credential status remains model-catalog-verified only; no model generation or paid API request was made. Mic remains off. Local signing only, no Apple Team ID/notarization. No DMG created.

## Superseding runtime snapshot — 15 December 2026

- Latest pushed commit and installed/running Preview: `255e972`. Installed bundle audit passed; main SHA-256 `a67bf3fc025b7199e07e72700b1f16d494b03a504a9e3ec93afaac04946449fe`; Pointer SHA-256 `78fad63bf3ccfe190a75e92ac2881f97a7e22fd50ccfa44bf909609463990732`. Process PID 790 runs from `~/Applications/Thozha Preview.app` with `--no-auto-listen`. Rollback `~/Applications/Thozha Preview.rollback-27390ea-before-255e972.app` independently audits as 27390ea.
- Full Swift suite **370/370**, browser companion **35/35 Node + 4/4 fixture**, Manifest V3 validation all pass. The exact installed bundle's offline smoke passed, and candidate-specific stream failure, reliability 6/6, and silent non-default output tests passed with zero provider requests.
- Dia host manifest was restored byte-for-byte to its saved original with the official scripts; temporary wrapper and fixture server are stopped. Earlier isolated openTab/cancel/reconnect evidence remains from the preceding acceptance batch.
- Gemini credential status remains model-catalog-verified only; no model generation or paid API request was made. Mic remains off. Local signing only, no Apple Team ID/notarization. No DMG created.

## Repository checkpoint update — 2f71aff (15 December 2026)

- Latest pushed repository HEAD is `2f71aff`; it adds the AX cache interleave regression and reconciled audit evidence. Installed application code remains 255e972 (no app source changes after that build); PID 790 still runs the installed bundle with `--no-auto-listen`, and the 27390ea rollback remains preserved.
- Full Swift suite: **371/371**. `AgentToolsTests`: **14/14** including fail-closed AX cache interleaving. Browser suite remains **35/35 Node + 4/4 local fixture**. No provider request, microphone capture, desktop action, or unrelated tab read occurred in the latest test batch.

## Repository head — eab1a59

- eab1a59 is a documentation/evidence-only descendant of 2f71aff; installed executable source remains 255e972 (PID 790, --no-auto-listen). Rollback 27390ea remains independently audited.
- Full Swift suite 371/371, extension 35/35 Node + 4/4 fixture, and Manifest V3 validation pass. No provider request, microphone capture, desktop action, or unrelated tab read occurred in the latest verification.
- PRIV-001 is closed as intentional shared reviewed memory; local-only records are excluded. AUD-15 is closed for misdirection risk: interleaving returns nil for stale observation IDs, and mutating tasks share the input lock. No live concurrent app operation was attempted.

## Current repository head — 8a8ebd5

- 8a8ebd5 only reconciles the register and evidence; installed/running executable remains source 255e972 (PID 790, --no-auto-listen). Full Swift is 371/371; extension is 35/35 Node + 4/4 fixture. Rollback 27390ea remains preserved.
- AUD-15 interleaving is verified fail-closed in an isolated reference-cache regression; concurrent real applications were not exercised. PRIV-001 shared global memory is intentional and documented, with local-only provider exclusion tests.
- Remaining: multi-step visual grounding not integrated into ObjectiveEngine; no paid-safe Gemini page-task inference; human full-duplex voice; Developer ID/notarization. No DMG created.

## Visual recovery implementation checkpoint — source working tree after 8a8ebd5

- Multi-step ObjectiveEngine recovery is now implemented in uncommitted source. It remains opt-in via an injected handler; Preview only invokes it after an AX-missing press/click when Screen Recording preflight, Gemini key presence, explicit user target authorization, non-sensitive app/page status, and any required consequential approval are satisfied. It captures the app window only, freshness/hit-tests the grounded point, and requires a fresh step postcondition. The engine bounds attempts to three, stops on cancellation, and never replays a dispatched unverified click.
- Synthetic tests cover fresh-proof success, absent proof without replay, cancellation after dispatch, per-task recovery cap, and approval denial before the handler. Full Swift suite **376/376**.
- This is not live visual acceptance: no screenshot or Gemini vision request was made. The next installed candidate includes a permission-only self-test that reads Screen Recording/Accessibility/microphone preflight state without prompting or capture. A no-charge Gemini tier still must be confirmed before live visual or browser-page inference.

## Installed visual-recovery candidate — a3bab27 (15 December 2026)

- Latest application source and running Preview: `a3bab27`, PID 38105, `--no-auto-listen`. Main SHA-256 `8c555315eff05c13e0e33d337b065532664f329a509106e6747211773c9b69bb`; Pointer SHA-256 `c841cbcb10e3b4dc72013eb0f6894d90591a17f8cff3c2986899d207c0de598d`. Bundle audit passes; rollback `~/Applications/Thozha Preview.rollback-255e972-before-a3bab27.app` independently audits as 255e972. The repo commit is a3bab27 (f0d7c86 is its preceding documentation checkpoint).
- Full Swift suite passes **376/376**; browser companion **35/35 Node + 4/4 fixture** and Manifest V3 validation pass. Installed offline smoke, stream failure, 6/6 quota-free reliability, and non-default playback-only setup pass.
- Installed permission probe reports Screen Recording granted, Accessibility trusted, microphone not authorized, with no capture, provider request or prompt. No screenshot was captured; visual Gemini recovery is only unit-tested and no-charge vision eligibility remains unknown. No DMG.


## Overnight continuation — working tree after `187a1ad`

- Latest published source at start of this continuation was `187a1ad`; installed Preview is a separate local build `38d07e0` at `~/Applications/Thozha Preview.app` (bundle audit passes; main SHA-256 `1df6ef3c97d0fae6eca697fc45b088e342c7552078456215a9942a04fbf4c3f2`, Pointer SHA-256 `5d9c745e0311f75207d9e07e3df3d6de51f297d313f8b8a4a9df69228f0c5298`). No Thozha or Firefox process was running at inspection. Existing `commercial/.build/` is untracked and preserved.
- Added a no-consent Firefox first-run detector to the disposable native AX fixture. Firefox 161 opened only the temporary profile, confirmed the profile argument and singleton process, and exposed the local fixture window behind its first-run Terms of Use dialog. The test reports `skipped`; it does not accept terms or click controls. Provider requests: 0.
- Reconciled DIAG-001: support exports omit detailed instructions, targets, window names and event details through an explicit sanitized schema. A new arbitrary-text regression verifies the export; focused diagnostics tests pass **7/7**, full Swift suite **377/377**. Detailed local capture remains explicit opt-in and regex-redacted; this test does not claim local strings are fully scrubbed.
- Browser extension source was unchanged: latest verified **35/35 Node + 4/4 local fixture**, Manifest V3 validation pass. Dia fixture acceptance from the previous cycle remains openTab/cancel/reconnect only for provider-driven page actions; original host manifest and server are restored/stopped.
- Remaining: T-01…T-04 test-quality follow-up for complete `ComputerToolService` surface/singleton isolation; no-charge Gemini inference eligibility; human microphone/voice acceptance; Firefox Terms consent and Safari isolated profile; Developer ID/notarization. Do not build a DMG or replace the installed bundle until functional gates are complete. Focus remaining work on actionable local verification, then publish an exact checkpoint.


## Computer wait cancellation correction — working tree after `84a664b`

- T-02 direct service testing exposed TOOL-001: `computer.wait` did not notice cancellation after its initial dispatch and could report success late. The production path now polls in 100 ms slices, honors the service cancellation closure and `Task.isCancelled`, and confirms cancellation once more before success.
- Direct regression `AgentToolsTests.testComputerWaitStopsPromptlyWhenCancelledAfterStarting` passes within 111 ms; focused `AgentToolsTests` **15/15** and full Swift **378/378** pass. This closes the wait cancellation defect; full direct tool-action coverage for click/key/menu/scroll/drag/focus remains a test gap.
- Current source has not yet been officially built/audited with TOOL-001. Build-only and exact-candidate smoke/permission/fixture checks are the next action; no installation or DMG is authorized until blocked functional acceptance closes.


## Direct computer-tool fixture preparation — working tree after `7e400ea`

- Added a guarded no-provider TextEdit self-test that exercises the production `ComputerToolService` calls for app launch, window listing/focus, observation, typing, key-based save, menu save and quit. It only proceeds when TextEdit was not already running and Thozha verifies a single process with a single window whose title contains the disposable fixture token before each action.
- The test compiled, then correctly reported `skipped` because TextEdit was already running; existing process/windows were left untouched. The full Swift suite remains **378/378**. The real tool-action sequence is still unverified pending an idle TextEdit window and the next official build.
- Latest candidate `7e400ea` was audited before this test harness change; no install or DMG was made. Preserve the installed `38d07e0` bundle and existing rollback.


## Official candidate verification — `cb5a2ce` (15 December 2026)

- The official build-only pipeline passes provenance (144 Swift files, zero third-party packages). Bundle audit passes for `/var/folders/qg/999j8n7s6rg9w4xmdzv1ywx00000gp/T/thozha-preview-build.BgXsL7/Thozha Preview.app`; main/Pointer SHA-256 `bfd7f3803b5f6354fbd0f57b71116491f0b4eb04b9ccdb4601ee162ede61609d` / `1d21b3355129c8b5eac9883ec6dd73a5205f45183dd729e78e3adb97343845af`. Local signature, no Team ID.
- On this exact candidate: offline AppModel/Pointer smoke passes; permission probe reports Accessibility trusted and Screen Recording granted, mic unauthorized, capture false, provider requests 0; disposable Thozha visual capture/OCR passes and leaves no image; native Firefox and direct TextEdit service fixtures safely skip on Terms consent and existing TextEdit respectively. The latter did not exercise direct UI actions.
- Full Swift **378/378**. Extension evidence remains **35/35 Node + 4/4 fixture** and Manifest V3 valid. No live Gemini generation, microphone, paid request, unrelated tab access, install, or DMG.
- Direct executable runs reproduce `sandbox_extension_issue_file_to_process ... Operation not permitted`, but every invoked self-test exits successfully. Candidate entitlements contain only Apple Events and audio-input, not App Sandbox; this diagnostic remains unattributed/nonfatal.
- Installed Preview remains local checkpoint `38d07e0`, not running. Do not replace or package until remaining browser/page, voice, Firefox/Safari, and Apple signing gates are resolved.


## Claude handoff checkpoint — current source `f909e42` (15 December 2026)

### ONBOARD-001 — Setup can report Ready without functional capability checks

- **Severity / status:** P1 · Core readiness model implemented; setup UI/AppModel integration still open
- **Evidence:** `SetupCapability`, transient `SetupCheckState`, `SetupCheck`, `SetupReadiness.canFinish`, and backward-compatible selected-capability defaults are in `Setup.swift`. Permissions now route denied requests to System Settings and refresh on app activation. `SetupTests` passes 16/16.
- **Still defective:** `SetupViews`/`AppModel` are not wired to the model. `LiveChecks.onAppear` still issues Gemini/reasoning generations; finish remains ungated; Ready summary equates key presence with voice readiness; Settings has “Run setup again” rather than a targeted Repair Setup path.
- **Required acceptance:** Fresh isolated profile; missing/invalid key; denied then granted permission and activation/restart recovery; user-confirmed safe mic/speaker, AX, screen recording, browser, automation and coding checks; no saved setting alone yields Verified.

### AUDIO-001 — CoreAudio `-10849` from voice-processing initialization order

- **Severity / status:** P1 · Source fix committed; installed-runtime verification blocked on mic permission
- **Root cause:** The old `VoiceEngine.buildPlayback()` prepared/materialized the I/O AudioUnit before `input.setVoiceProcessingEnabled(true)`. Apple’s local SDK maps `-10849` to `kAudioUnitErr_Initialized`; microphone denial is a separate `-10847`.
- **Correction:** `VoiceEngine` now configures voice processing before preparing the graph, reports stage-specific failures, and cleans up taps/engine on failure. `preflightFullDuplex()` and `playLocalTestTone()` are local/no-provider tests. `AudioPreflightTests` passes 3/3.
- **Still open:** Installed app remains `cb5a2ce`, so the source fix is not installed. Preflight on this machine returned `permission_required`; Vijay has not granted microphone access. No full-duplex capture or tone playback was performed.

### CRED-003 — Keychain exists but the running app process used the development store

- **Severity / status:** P1 · Migration preserved existing Keychain value; Keychain-only runtime verification pending restart
- **Evidence:** Keychain account `gemini` exists under the Preview service; Settings’ non-overwriting migration reported “existing Keychain entry left unchanged” and retained `credentials.dev.json`. The `devCredentialStore` defaults opt-in was removed and launch environment is off, but the already-running PID 21368 retains its startup store instance and still displays development-file status.
- **Next:** Restart only after integrated UI/corrected candidate is ready; confirm Settings reports Keychain and run the non-generative “Verify saved key”. Do not print or replace either value.

### EXT-003 — Free-tier inference allowance is unknown

- **Severity / status:** P1 · External/user confirmation required
- **Evidence:** Provider readiness now distinguishes models-list credential validation from inference allowance. No generation or paid request was made. A models-list 200 leaves inference allowance unknown.
- **Next:** Vijay must confirm the exact Google AI Studio project has available no-charge quota. Do not run Gemini text/Live inference before that confirmation.

## Current integrated evidence at `f909e42`

- Main branch has three commits over the last pushed checkpoint: `bb82d7f` provider readiness, `433a78c` audio preflight/voice processing order, `f909e42` setup readiness and permission recovery. The source changes are cherry-picks from isolated branches; those worktrees remain clean and preserved.
- Integrated focused command `swift test --package-path commercial/app --filter 'SetupTests|ProviderReadinessTests|AudioPreflightTests|CredentialCacheTests|DevelopmentSecretStoreTests'`: **41/41 passed**. Full suite has not been rerun after these commits. Last full baseline at `cb5a2ce`: **378/378**.
- Main working tree contains only this documentation update plus untracked `commercial/.build/`; the earlier lead draft remains safely in `stash@{0}`. Push this handoff checkpoint before Claude takes over.

## Superseding final local acceptance — 315d503 (15 December 2026)

The earlier handoff and runtime snapshots are historical. This section records the installed candidate acceptance; details and sanitized evidence are in [FINAL-ACCEPTANCE-315d503.md](FINAL-ACCEPTANCE-315d503.md).

| Finding | Final status | Evidence / remaining action |
|---|---|---|
| ONBOARD-001 functional setup and Repair Setup | **RESOLVED — installed UI verified** | Repair Setup reopened the actual app without losing conversations or Keychain access. Every enabled check was functionally verified, optional Screen Recording was explicitly skipped, Continue enabled, and Vijay completed onboarding. |
| AUDIO-001 CoreAudio `-10849` | **RESOLVED — real hardware verified** | Installed Preview received local mic input; Gemini Live returned audio; Vijay heard the local tone. No `-10849` recurred. |
| CRED-003 Keychain-only runtime | **RESOLVED — installed UI verified** | The installed Setup check validated the Keychain credential through the non-generative model catalog. No credential value was displayed or copied. |
| EXT-001/003 Free-tier Gemini | **RESOLVED for this acceptance** | Vijay confirmed AI Studio Free Tier. A text READY inference passed after Setup was aligned with the production same-key Gemini fallback policy; Live output passed. No paid vendor fallback or purchase was used. |
| BROW-001 Dia browser actions | **RESOLVED — live fixture verified** | Dia v0.1.6 completed exact-origin tab open, Gemini-planned click, two-step fill/save, cancellation before action, cancellation at the first action boundary, independent loopback outcome checks, and reconnection (polls 188→191). Fixture server and temporary token were removed. |
| INT-001 visual recovery | **LIVE VERIFIED with bounded evidence** | A Calculator voice objective recovered from an AX-missing display via the user-requested, app-window visual path. The capture was disclosed, sent only to Gemini for that request and not stored. Vijay confirmed the displayed result was 4; Calculator exit was independently checked. |
| HUM-001 voice/microphone | **HUMAN ACCEPTED for tested scenarios** | On the installed app Vijay ran the local mic meter, confirmed the tone, and used English, Tamil/Tanglish, and an interruption in Gemini Live. Wake-word, ambient-speech rejection and wider pronunciation coverage remain untested. |
| Codex coding delegation | **INTEGRATION VERIFIED** | Real Codex CLI built a temporary word-counter project (3 sandboxed tests passed), fixed a seeded `add` bug (1 test passed), reported progress and cancelled a separate task with no child process left alive. The harness recorded zero API-provider calls. |
| DIAG-001 sanitized export | **INSTALLED UI VERIFIED** | Diagnostics UI saved a 97-row sanitized export to `/tmp/thozha-sanitized-traces-315d503.json`. Schema inspection found only allowlisted fields and no prompt, target, app/window, conversation, task or page-text fields. |
| T-01…T-04 direct `ComputerToolService` action matrix | **PARTIAL — acceptance gap, no product failure established** | Calculator was controlled through the installed production objective/visual-recovery path and the user confirmed its result. A direct `scrollclick` CLI acceptance hung in its main-thread semaphore wait and was terminated. Closing its disposable TextEdit window surfaced a pre-existing iCloud TextEdit window; it was left untouched. Full direct click/key/menu/scroll/drag/focus coverage remains unverified. |
| `calculator_keypad` refusal-planner acceptance | **RESOLVED — 9/9 actual Calculator displays verified** | The first run had no Calculator process and correctly did not launch one during observation. After explicitly launching the disposable Calculator, the deterministic `ArithmeticAppPlanner` completed 9/9 calculations with zero planner/provider calls and fresh AX display verification; Calculator was then closed. |
| BROW-002 Firefox/Safari packages | **OPEN — unsupported platforms** | Dia/Chromium is accepted; Firefox and Safari extensions are not packaged or claimed supported. |
| EXT-002 Developer ID/notarization | **DEFERRED by owner** | The local-signed candidate has no Team ID; `spctl` rejects it. No Gatekeeper bypass, DMG, notarization, purchase or public distribution. |
| Extended soak, Personal parity, independent security review | **OPEN — broader release work** | Full regression and bounded live acceptance passed; long soak, comparable Personal 5.5.1 benchmark, and independent security review are not claimed complete. |

Installed app source checkpoint: **315d503**. Published repository HEAD: **0caee7c** (documentation/evidence-only descendant). Full Swift **396/396**, browser **35/35 Node + 4/4 fixture**, release tooling **12/12**, provenance **PASS** (148 Swift files, zero third-party packages). The local candidate is suitable only for this authorized Mac; do not distribute it to other machines.

## Native control completion — 15 December 2026 (installed `7075f58`)

Lead implementation pass on `codex/commercial-integration`, on top of the preserved checkpoint `7e34509`. All results below come from the installed bundle `~/Applications/Thozha Preview.app` (`7075f58`, local signature, Accessibility granted by the owner). Evidence: `evidence/native-control-2026-12-15/`.

| Item | Finding | Status | Evidence |
|---|---|---|---|
| R-01 `axFixture` readiness | Fixture polled for any window instead of the named one and failed after the persistence change | **Corrected** | Readiness now lists windows through the production path, focuses the uniquely named token window and re-observes it; the same path is exercised by the matrix (`list_windows`/`focus_window`, 10/10 runs) |
| R-02 stale Freebuff branch | Clone is 44 commits behind `3674de4`; a merge would delete accepted work | **Closed by policy** | Work continued on `codex/commercial-integration`; the stale clone was never merged, cherry-picked or copied over |
| R-03 save false success | `cmd+s`/Save fell back to `waitForEffect`, so unrelated UI changes verified a save | **Fixed** | Save paths never fall back to effect checks; no observed write returns `unverified`; key save and menu save independently verified against file bytes in three consecutive runs |
| R-04 missing regression coverage | No unit tests for the new helpers | **Fixed** | 21 new tests in `SaveVerificationTests`; integrated suite **419/419** |
| R-05 document body heuristic | "Longest text value" could target a search field | **Fixed** | `documentText` uses the resolved target, else exactly one non-empty text area; multi-area ambiguity returns `nil` instead of guessing. Unit tests cover both |
| R-06 per-character penalty | Global default forced 1 char per event for every app | **Corrected** | Native editors stay at 1 grapheme per event; web contenteditable uses 16. Global default retained at 1 for safety; cost measured only qualitatively |
| R-07 documentation inconsistency | Handoff claimed a commit that did not exist | **Resolved** | Checkpoint `7e34509` and the implementation commits are real and pushed |
| R-08 unbundled launch trap | `UNUserNotificationCenter.current()` trapped outside a bundle | **Fixed** | Notification access is gated on a real bundle; unit/integrated runs from SwiftPM no longer crash |

Additional corrections in the same pass:

- Typed content is preserved byte-for-byte: `type` reads raw arguments instead of the trimmed helper.
- Focus must belong to the observed window *and* inside the target element; the permissive "any group in a web area" rule is replaced by an ancestor walk.
- `click` supports double-click (`clicks: 2`) and explicit hit-tested `x,y` points; the selection is read back as proof.
- `drag` accepts hit-tested coordinates and verifies the resulting selection.
- Document reads for verification are limited to regular, non-symlinked files ≤ 4 MB outside credential directories, and never return content to the caller.
- Rich text (RTF/HTML) is compared after text extraction; unsupported formats report "written but not compared" instead of claiming a content match.

### Verified native matrix (`evidence/native-control-2026-12-15/native-matrix.json`, 0 provider requests)

| Capability | Result |
|---|---|
| Exact typing: leading/trailing whitespace, Tamil, multiline, 113-character payload | Typed and **byte-identical on disk**, save content-verified |
| Menu `File > Save` | Content-verified against file bytes |
| Scroll down / up | Both changed visible content |
| Double-click | Selected the Tamil word `ஒன்று` |
| Drag | Selected `தமிழ் வரி ஒன்று` via coordinate drag |
| Window focus isolation (two documents) | Marker landed only in the focused document in both directions |
| Save As sheet | Sheet detected, `Cancel` pressed, recovered to the document, file unchanged |
| Second application (Stickies) | Typed text visible in the note, then cleared and closed |
| TextEdit acceptance ×3 | `passed` each run; key save and menu save independently verified |
| Fixture cleanup | 2 windows closed, **0 leaked**; TextEdit session restored |

### Truthful limitations

- TextEdit's own macOS "double space → period" preference rewrites trailing double spaces; Thozha reports the resulting mismatch as `unverified` rather than claiming success. The matrix avoids that pattern so it tests Thozha, not the OS preference.
- Finder's AX tree on this host does not expose folder items, so the drag and second-app proofs use the document and Stickies instead. Finder rename/drag remains unverified.
- Stickies persists note text lazily; the note was confirmed through its visible value, not through its database file.
- Voice, microphone, browser pairing and signing/notarization gates are unchanged by this pass.

## Microphone permission and live provider acceptance — 15 December 2026 (`09ce5bf`)

The installed bundle was inspected before any request. Evidence: `evidence/microphone-live-2026-12-15/`.

| Field | Installed `7075f58` | Earlier `pre-ac1b747` |
|---|---|---|
| Bundle identifier | `com.vijayraghavan.thozha.preview` | `com.vijayraghavan.thozha.preview` (same) |
| Signing authority | `Thozha 3.0 Local Code Signing` | same local authority |
| Team identifier | not set | not set |
| Designated requirement | stable local requirement | same |
| CDHash | `d13c65d…` | `0768353…` (expected: different build) |
| `NSMicrophoneUsageDescription` | present | present |

TCC records access against the app's code identity, not its display name. Rebuilding changes the CDHash, so the installed build had never asked for the microphone and was absent from the Privacy list even though older copies were listed. No permission was reset, no TCC database was edited, and no rollback bundle was touched.

### What changed in the product

- The **Repair Setup microphone row performs the real system request** (`AVCaptureDevice.requestAccess`). If access is already denied, the row opens System Settings instead of silently doing nothing.
- **Onboarding** already reports the live authorization state and blocks the voice capability until access is granted.
- A **permission-change observer** now runs on normal launch: when macOS grants access while the app is open (for example from Repair Setup or System Settings), the app refreshes setup checks and clears a stale "permission needed" message without a restart. A denied state keeps the actionable Repair Setup guidance.
- `--repair-setup` reopens onboarding at the Permissions stage without modifying conversations, keys or preferences; it is the supported support path after an update.

### Verified on the installed bundle

| Check | Result |
|---|---|
| Preflight | `microphone_authorized: true`, `accessibility_trusted: true` |
| Request through the Repair Setup path | `not_determined → authorized`, `granted: true` |
| Grant after a rebuild | `1077b2c → 09ce5bf` kept `authorized` |
| Real capture (audible stimulus) | `captured`, peak **0.129** then **0.103/0.070**, 3–9 of 100 samples above threshold |
| Capture side effects | `audio_persisted: false`, `provider_requests: 0` |
| Full-duplex preflight | `status: ready`, `provider_requests: 0` |

### Live free-quota acceptance

- **Provider probe:** one Gemini call returned an answer; the acceptance script's strict `== "125"` comparison failed because the model added prose. Reported as not verified rather than adjusted after the fact.
- **Planning:** `gemini-plan` returned one `click` step, the target resolved in the observation, and a completion criterion was present (1 call).
- **Gemini Live:** session ready in 317 ms; first audio in 1.22 s; **4.94 s of audio**; correct self-identification; a valid `delegate` tool call for TextEdit; a Tamil/Tanglish answer to a Tamil prompt.
- Usage came from the Preview development credential on the free tier. No paid API, Claude, Antigravity or extra Codex quota was used. The Live session is not counted by `UsageLedger` (it reports `calls: 0`), which is a metering gap, not a free request.

### Still open

- Speaker playback was not confirmed by a human listener; only the full-duplex preflight and Live audio byte counts are evidence.
- Wake-word, barge-in and interruption behavior need a live speaking session.
- Screen Recording, Firefox/Safari pairing, Developer ID signing, notarization and clean-machine install remain open.

## Final local beta — 2c8fb62 (15 December 2026)

Source checkpoint `2c8fb62` includes the preserved OpenCode work (`683ab8e` Live usage metering and held-out objectives, `2a934a2` diagnostic/cancellation fixes), `9d21ee3` already-saved document verification, and the Calculator bundle-ID correction. Evidence: `evidence/final-beta-2c8fb62/`.

| Requirement | Result on final build | Evidence |
|---|---|---|
| Voice metering | Gemini Live `usageMetadata` is parsed and accumulated without double counting. Measured usage is recorded first; an explicit estimate is used only when the provider sends none. Prior live acceptance on `2a934a2` (same metering code) recorded **3593 in / 432 out tokens**, `calls=1, measured=1, estimated=0, live=1`, and completed identity, delegate and Tamil turns. | `evidence/final-beta-2c8fb62/live-metered-2a934a2.json` |
| Visual grounding | Permission preflight: Accessibility trusted, Screen Recording granted, microphone authorized, no capture/prompt. Local app-window capture/OCR fixture passed, saved no image, sent no provider request. Prior INT-001 live visual-recovery evidence on `315d503` is unchanged; no new live vision request was made. | `permission-probe.json`, `visual-capture-probe.json` |
| Unfamiliar task execution | Held-out native objectives on the installed `2c8fb62` passed **4/4**: TextEdit replace+save exact on disk, contextual append kept both tokens, Calculator area `391` verified from AX (`value:391`), cancellation stopped at the boundary with 0 post-cancel steps. Used 7 free-tier Gemini calls; no paid provider. | `heldout.json` |
| Reliability and cleanup | `sim-reliability` **6/6** with 0 external requests and 0 desktop actions; stream-failure cleanup clears partial text; playback-only audio setup selects a non-default output with 0 buffers and no microphone. Offline smoke passes. | `sim-reliability.json`, `stream-failure.json`, `audio-output-setup.json`, `offline-smoke.json` |
| Build and install | Official pipeline installed `~/Applications/Thozha Preview.app` (`0.1.0/2c8fb62`). Bundle audit: 0 failures, valid local signature, no Team ID. Main SHA-256 `3ab24753e19301cf3b8070e678cf25dd93df605251337af64a1ca91b415b4ee8`; Pointer SHA-256 `200bca426eaf4b12b08aef71535c99aeb5c2431153c288b0dc37f5e4e95bff86`. | `bundle-audit.json`, `installed-build.json` |
| Rollback and tests | Previous installed `2a934a2` preserved as `~/Applications/Thozha Preview.rollback-2a934a2-before-9d21ee3.app`; its audit passes. Swift suite **428/428**; provenance **PASS** (151 Swift files, 0 third-party packages). | `rollback-audit.json` |

The held-out run closed its own TextEdit/Calculator fixtures and left no fixture window or process behind. It is a local install with local signing; Developer ID/notarization and Gatekeeper distribution remain open. Human voice/wake-word/ambient acceptance and the broader external gates are unchanged.

## Latest independent local acceptance — 16 December 2026

The 315d503 and 2c8fb62 sections above are historical, not evidence for the current source. The current source is `36109fa`; the current local acceptance and issue-by-issue evidence are recorded in [BETA-1-QA-2026-12-16.md](BETA-1-QA-2026-12-16.md).

| Issue area | Current status | Evidence / remaining action |
|---|---|---|
| Natural-language app target preservation | **FIXED; live Calculator objective verified** | Comma-clause parsing could turn “leave the app open” into an app name. Resolver now preserves the user-named Calculator and dispatch checks the target before structured/free-form execution. Tests cover exact phrasing; live `21 × 14 = 294` task was verified in Calculator and independently read by AX. |
| Native app foreground activation | **FIXED in tested Preview** | Background Calculator actions previously timed out waiting for frontmost focus. LaunchServices activation now waits for system-wide AX focus and revalidates the current target. The held-out Calculator task passed on the updated source. |
| Fresh onboarding Accessibility probe | **FIXED; fresh-profile UI verified** | Global hit-testing missed the Thozha marker despite a successful Finder AX query; the exact coordinate/TCC cause was not isolated. The probe now finds the marker inside its uniquely titled own-window AX tree and uses that window's display for Pointer geometry. Automatic check passed in fresh onboarding. |
| Functional onboarding / Repair Setup | **VERIFIED for text-only setup** | Fresh UI completed ten steps, validated the existing Preview credential, ran one Free-tier Gemini test, verified existing Codex CLI sign-in and reached the workspace. Repair Setup reran Permissions→Ready without clearing setup state. Voice and browser remained optional and explicitly deferred. |
| Free-tier Gemini and Codex CLI | **LIVE VERIFIED for minimal setup requests** | Gemini catalog validation sent no generation; one explicit `READY` request succeeded after Free-tier confirmation. Codex CLI 0.177.3 answered its minimal request in 5.193s. No paid fallback or credential value exposure. |
| Codex coding delegation backend | **INTEGRATION VERIFIED; Preview Activity UI open** | Real Codex CLI built a temporary word counter (3 sandboxed tests), fixed a seeded `add` defect (1 sandboxed test), and cancelled a third task with no process tree remaining. Task store recorded 5/8 progress events. This harness verifies the backend, not rendered Preview Activity UI progress. |
| Browser companion live actions | **OPEN — environment/tooling blocker** | Isolated Preview reports bridge listening but not paired. This chat has no browser surface (`Local browser access is unavailable for this chat`); no Dia tab was read or changed. Existing simulation tests do not count as live acceptance. Pair and run the authorized fixture when a direct browser API surface is available. |
| Voice hardware / Dynamic Island | **PARTIAL preflight; human acceptance OPEN** | On the committed candidate, output-only graph setup passed on a non-default device (no buffers/mic/provider); full-duplex preflight returned Ready with no persisted audio/provider request. No `-10849` occurred in those preflights. Unattended acceptance did not capture microphone input, play/confirm a speaker tone, test interruptions/wake-word/ambient speech, or capture Dynamic Island states. Human-present testing required. |
| T-01…T-04 direct tool matrix | **OPEN** | The production Calculator objective passed; direct `ComputerToolService` click/key/menu/scroll/drag/focus coverage remains incomplete. |
| Regression / local bundle | **PASS** | Swift **470/470**; extension **38/38 Node + 4/4 Python**; release tooling **12/12 Python**; native-messaging **13 total, 8 skipped**; provenance pass; bundle audit zero failures. Local signing only. |
| Beta 1 / external distribution | **FAIL / deferred** | Do not build or distribute a final DMG while live browser, human voice and other gates remain open. The candidate has no Team ID and no notarization; do not bypass Gatekeeper. |

## Independent acceptance corrections — source checkpoint `84bea3b` (16 December 2026)

### PRIV-003 — Native file panels exposed unrelated file metadata to Gemini

- **Severity / status:** P1 · Source correction included in `84bea3b`; runtime isolation verification still required
- **Evidence:** A Gemini-backed Calculator→TextEdit task opened TextEdit's Open dialog. The prior `AXEnvironment.walk` included AX row/cell/static-text labels, and the observer also appended unrelated window titles and recent-file menu entries. Since the planner receives the observation, unrelated document names may have been in a Gemini planning request. The sanitized execution trace does not retain the exact provider payload, so the exact transmitted strings cannot be reconstructed. No document was opened or modified; the disposable test file was not created.
- **Correction:** File-selection panels are detected using window/subrole/title plus file-list roles, without reading their content. List subtrees, text values, filename attributes, document paths, recent-file menu entries and other window titles are excluded. Safe dialog buttons remain available to the planner.
- **Regression:** `ObservationPrivacyTests` covers file-panel classification, list-node suppression, safe dialog controls, and recent-file menu filtering. These tests pass in the 485/485 Swift suite.
- **Runtime correction evidence:** the sanitized `native-file-panel-privacy` probe passed on exact build `ca046e3`: file-list roles, recent-file menu entries and document paths were absent; a safe Cancel control was present and dispatched; provider calls and logged content were zero. See `evidence/compound-ca046e3/native-file-panel-privacy.json`.
- **Remaining acceptance:** The prior provider payload is not retained, so the exact strings that may have been sent cannot be established. After Vijay closes TextEdit, run one disposable new-document/save objective on the exact `ca046e3` build and independently verify only the newly created file bytes. Do not inspect pre-existing TextEdit content.

### INT-002 — Compound objectives were truncated before execution

- **Severity / status:** P1 · Full-request preservation and pre-action multi-app planning implemented in `85cfd84`/`db7aa8d`; end-to-end save stage remains unverified on `b4d342a`.
- **Evidence:** Three real Gemini Calculator→TextEdit runs failed the full objective: the earlier `7285783` run was incorrectly marked `done` after Calculator only (7 steps, 0 planner calls, no file); two later runs ended `unverified` after 13 steps and 7/6 planner calls, also with no file. The later task trace showed a failed `type` action during the Calculator phase, followed by TextEdit actions. Calculator-only objectives and their numeric outcomes are covered separately.
- **Root cause:** On the live run, the user message contained both Calculator and TextEdit outcomes, but `IntentRouter` supplied a shortened Calculator-only objective to dispatch. `dispatch` used that summary as the task objective; the deterministic arithmetic path completed it. In a subsequent full-request run, Calculator verified, but the TextEdit save stage ended unverified in the Save-panel flow.
- **Correction:** Computer dispatch now preserves the complete latest user request. Explicit multi-app objectives bypass deterministic local shortcuts; the host rejects partial direct plans before the first action. Gemini decomposition has 1–4 final proofs per stage, detailed content-free validation feedback, scalar-proof normalization, shared budgets/cancellation and independent filesystem checks. No app pair is hard-coded.
- **Regression:** `IntentTests` verifies full-source preservation and follow-up behavior. `ObjectiveDecompositionTests` covers generic handoff, multi-proof enforcement, no action before decomposition, scalar proof normalization, pre-existing-value rejection and stage failure. `ObservationPrivacyTests` covers collapsed Save panels and generic value-free field labels. Latest full suite: **492/492**; focused decomposition **9/9** and privacy **11/11**.
- **Remaining acceptance:** The latest live 37×12 request reached two stages and independently verified Calculator, but TextEdit/save remained unverified; no target file was created. Re-test exact source `81bc8e4` only after TextEdit is safe/closed. Verify the final saved bytes and new window state. Do not label prior Calculator-only results as full-task passes.

### REL-UI-001 — Cold Keychain lookup blocked Preview launch

- **Severity / status:** P1 · Reproduced on `db23054`, corrected in `ca046e3`; exact-candidate UI attachment now passes.
- **Root cause:** A main-thread sample showed `ChatView.hasOpenAIKey` synchronously calling `CachedSecretStore.get` → `KeychainStore.read` → `SecItemCopyMatching` before the SwiftUI run loop finished. `AppModel.init` also made a cold API-key read. CUA timed out because the app was still in its launch path.
- **Correction:** Unknown main-thread reads return immediately and schedule a single background noninteractive Keychain read. UI readiness reads use cached status; async actions retrieve values off-main; state callbacks contain only account and readiness state. An explicit test exercises a delayed read without using or printing a real credential.
- **Verification:** `CredentialCacheTests` 4/4; full Swift suite 488/488. Exact `ca046e3` candidate attached via normal Launch Services in under one second. Settings state confirmed the supported Preview development backend after explicit opt-in; no credential value was exposed. See the QA update in `BETA-1-QA-2026-12-16.md`.

### PRIV-004 — CUA attachment returned unrelated TextEdit iCloud list metadata

- **Severity / status:** P1 privacy incident · No files were opened or modified; no provider request was made from the CUA inspection. User was informed and told to close TextEdit. Do not inspect that list again.
- **Evidence:** A CUA `getApp("TextEdit")` call restored an Open dialog and automatically emitted its iCloud file-list metadata into assistant context. The filenames and metadata were not copied to repository files or diagnostics. The native provider-observation filter separately omits file-list rows and values; this incident was from the computer-use tool's unfiltered app attachment, not a Gemini request.
- **Action:** Stop CUA inspection of TextEdit and browser tabs. Use only the in-app sanitized self-test, or wait for Vijay to confirm the app is fully closed before bounded fixture work. Avoid a final DMG until native acceptance is complete.

### BROW-003 — Dia live browser acceptance deferred by owner

- **Severity / status:** Beta 2 scope · Not a Beta 1 acceptance claim
- **Evidence:** The one authorized native Dia AX fixture retry returned `skipped` before reading controls because the test's exact URL identity check did not match Dia's exposed AX document attribute. It made no page action and issued no provider request. Native Messaging pairing remained unavailable.
- **Decision:** Vijay directed that the extension be deferred to Beta 2 if pairing was not immediately possible. No further extension pairing or registration work was attempted after that instruction.

## Final acceptance status — `f394a2b`

- **INT-002:** The source-level route truncation is corrected and regression-tested. Live Calculator verification passes within staged execution, but the TextEdit Save stage remains **unverified**; the latest `/private/tmp` output target did not exist after the run. The failure reason available to Activity is only “Subtask 2 of 2 was not verified”; do not infer a specific invalid field.
- **Save-panel reliability/privacy:** Source now detects attached collapsed Save/Open sheets, exposes only generic safe field labels, suppresses field values/list rows/paths, and blocks visual screenshot fallback for file panels. Focused unit tests pass; actual save acceptance has not passed.
- **PRIV-004:** A CUA attachment to TextEdit returned unrelated iCloud file-list metadata into assistant context. No file was opened or modified, and that CUA operation made no provider request. The metadata was not copied to persistent evidence. No further TextEdit or browser-list inspection should occur; use only an authorized isolated fixture.
- **Current verification:** Swift **493/493**; focused privacy **12/12**, decomposition **9/9**, intent **5/5**. Latest source is pushed at `f394a2b`; `81bc8e4` was build-audited. `f394a2b` needs its build/audit and one authorized live retry after TextEdit is closed.
- **Release decision:** Beta 1 is **FAIL / incomplete** until the compound save result is independently verified. No DMG/public installer; Developer ID and notarization remain deferred. Extension remains Beta 2. Rollback and `commercial/release/` are unchanged.

### Latest runtime attempt — build `498a011`

- New held-out objective `19 × 19 = 361` plus a disposable TextEdit document reached two stages; Calculator's result verified. The save stage ended unverified after 16 steps/6 planner calls. The requested `/private/tmp/ThozhaBeta1Compound-498a011.txt` did not exist afterward. No completion claim or DMG follows from this run.
- Source `f394a2b` now prevents visual recovery screenshots while a file panel is active, but the live save interaction still fails. Further acceptance needs a targeted save-stage fix before another live attempt.

### User-requested local DMG — 16 December 2026

- `/Users/vijay-25589/Desktop/thozha-16dec.dmg` was built by the official `--build-only --dmg` pipeline from build marker `38f0dd9` (source tree `f394a2b` plus docs-only commits). Provenance, bundle audit, mounted-bundle audit and `hdiutil verify` passed. SHA-256: `55458aba919dc65a9aefc92373f63be2e8b0b81b4a529f3201d8318b7c1e634a`.
- This is a local Preview DMG, not a Beta 1 pass, Developer ID-signed or notarized distribution. Do not bypass Gatekeeper. Existing installed Preview, rollback and `commercial/release/` were not changed.
