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
| AUD-12 trace writes block caller on serial queue | **Verified** | Trace mutations enqueue ordered snapshots on the existing serial persistence queue rather than synchronously waiting. Eventual ordered persistence test passes; full suite 371/371. |
| AUD-13 repeated `Observation.facts` construction | **Verified** | `Observation` now memoizes its fact set behind a thread-safe per-value cache and resets it on relevant property mutation. A 700-control regression proves repeated checks reuse one build and mutating a copy does not poison the original. |
| AUD-14 selected audio output may be unavailable before graph starts | **Verified for playback-only setup; microphone session remains open** | Playback nodes are attached/connected and the engine graph is prepared before output AudioUnit device selection. The isolated installed-app hardware test selected an available non-default output, started/stopped the playback-only graph, scheduled zero buffers, opened no mic, and made zero provider requests. Full duplex and voice capture still require Vijay. |
| AUD-15 shared AX reference cache | **Verified fail-closed interleave; no misdirected action** | Observation-scoped IDs and PID checks reject stale targets after a later observation replaces the single slot; `AgentToolsTests.testAXReferenceCacheInterleavingRejectsStaleTargetInsteadOfReturningAnotherObservation` returns nil for the old ID. Mutating tasks use shared `DesktopInputLock` exclusivity/wait/cancellation. No concurrent device interaction was run. |
| AUD-16 user-visible results corrupted by diagnostic redaction | **Verified** | User-facing sanitizer preserves ordinary email/order identifiers while diagnostics keep broad redaction. Diagnostics and persistence tests pass. |
| T-01…T-04 audit test-quality gaps | **Partially verified** | Added negative regressions for PTT, wake multi-tools, type/click, numbers, wait, bounded dedupe, AX cache interleaving, redaction, trace persistence, configured cooldown and cached facts; AppModel stream cleanup has an installed-app injected failure test. Full `ComputerToolService` surface and singleton isolation remain open. |

Focused verification on 15 December: native privacy tests **8/8**, `AgentToolsTests` **14/14**, and the integrated Swift suite **371/371**. The browser companion passed **35/35 Node + 4/4 local fixture** and Manifest V3 validation. Runtime `sim-reliability` passed **6/6**, stream-failure injection passed, and playback-only setup on a non-default output passed; all made zero provider requests, and these runtime checks made zero desktop actions/microphone access.

## Open implementation issues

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

- **Severity / status:** P1 · Deterministic fixture open/cancel verified live; DOM click/form remains blocked on paid-tier verification
- **Affected capability:** Paired Dia tasks on the disposable localhost fixture
- **Reproduction:** `ThozhaAcceptance acceptance-run 'Open http://127.0.0.1:18766/ in a new tab'` returned the generic acceptance-request error while diagnostics showed no Gemini key.
- **Expected / actual:** An explicitly authorized, exact-origin local fixture tab open should use the deterministic `tabs.create` path without model generation. The acceptance fixture disabled the direct-URL path, then required Gemini before queuing a task.
- **Root cause:** `startBrowserExtension` sets `directURL = nil` for every `acceptanceFixture` and checks for a Gemini key before task creation.
- **Files:** `commercial/app/Sources/ThozhaPreview/AppModel.swift`, `BrowserExtensionEnvironment.swift`, `ThozhaAcceptance/BrowserAcceptanceClient.swift`.
- **Correction:** Only allow deterministic new-tab creation for credential-free HTTP on `127.0.0.1:18766`; allow acceptance tasks deliberately paused before their first action without a provider.
- **Dependencies:** Dia Native Messaging host must point to the same isolated socket as Preview; localhost fixture server must be running.
- **Acceptance:** Dia v0.1.6 reported paired/connected and polls advanced. An app-originated exact-origin `openTab` task reached `done`; the independent fixture API remained `State: ready`, revision 0. A paused acceptance task reached terminal `cancelled` before any page action. The temporary host wrapper currently points to `/tmp/thozha-live-acceptance-a91c1a1`; restore the original host manifest after fixture checks. Click/form/multi-step actions still require inference and remain unrun under the no-paid-usage constraint.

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

- **Severity / status:** P2 · Confirmed capability gap; no live failure reproduced
- **Affected capability:** Unfamiliar native applications with AX-hidden controls
- **Reproduction:** `AppModel.makeEngine` constructs `ObjectiveEngine` with `AXEnvironment`; screen capture/grounding is available in separate screen-description and single-control click paths, not in the multi-step observation loop.
- **Expected / actual:** When expressly authorized and permitted, an unfamiliar multi-step task can use AX first and visual grounding as a bounded fallback. Current objective planning sees AX observations only.
- **Root cause:** No visual-observation adapter is connected to `ObjectiveEngine`.
- **Files:** `AppModel.swift`, `AppModel+Vision.swift`, `AppModel+Click.swift`, `ThozhaAX/AXEnvironment.swift`.
- **Correction:** After other P1 work, decide whether a bounded per-step grounding hook is in closed-beta scope; preserve sensitive-app exclusions, user authorization, freshness, hit testing, and independent postconditions.
- **Dependencies:** Screen Recording permission and authorized fixture app.
- **Acceptance:** AX-hidden custom control succeeds only after explicit visual authorization; denied/sensitive/stale cases do not capture or act; no postcondition means unverified.

### VOICE-001 — Some conversational safety phrases are English-only

- **Severity / status:** P2 · Confirmed source gap, not human-tested
- **Affected capability:** Tamil/Tanglish wake-word, pause, and stay-quiet behavior
- **Reproduction:** Listening/transcription hints support English/Tamil/Tanglish, while `AddressedSpeechGate` / pause phrase matching includes English forms and wake-name matching is English token/fuzzy matching.
- **Expected / actual:** Equivalent supported-language stop/pause phrases should safely close the speech gate; some non-English equivalents are not recognized by deterministic gates.
- **Root cause:** Multilingual transcription does not provide multilingual phrase normalization for deterministic safety commands.
- **Files:** `AmbientSpeechFilter.swift`, `AppModel.swift`, `LiveSession.swift`.
- **Correction:** Add reviewed language-specific stop/pause phrase recognition without broadening tool execution authorization; never infer a wake word from ambient speech.
- **Dependencies:** Synthetic multilingual fixtures; human microphone access is separate.
- **Acceptance:** Addressed and ambient English/Tamil/Tanglish fixtures verify tool gate, pause, interruption and no false dispatch; use synthetic audio until a user grants microphone access.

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

- **Severity / status:** P2 · Confirmed limitation, no leak reproduced
- **Affected capability:** Opt-in detailed execution traces and support export
- **Reproduction:** Diagnostic redaction applies patterns and bounds; arbitrary personal data formats can fall outside known patterns.
- **Expected / actual:** Exports should contain only fields explicitly approved for support. Regex redaction is not a proof that arbitrary PII is absent.
- **Root cause:** Detailed trace capture stores text then sanitizes by known patterns.
- **Files:** `ExecutionDiagnostics.swift`, diagnostics UI and tests.
- **Correction:** Prefer allowlisted event fields or a preview/review step; keep capture off by default and avoid raw instructions/page text.
- **Dependencies:** Support-data requirements.
- **Acceptance:** Synthetic secrets, unusual identifiers, long numbers and arbitrary personal strings never appear in exported artifacts.

### BROW-002 — Firefox and Safari are not packaged/registered by this companion

- **Severity / status:** P2 · Confirmed support gap; native Accessibility remains separate
- **Affected capability:** Browser extension integration
- **Reproduction:** Current manifest/registration targets Chromium/Chrome and Dia. No Firefox registrar or Safari Web Extension app target is present.
- **Expected / actual:** Browser acceptance is scoped to supported browser integrations. Native Accessibility remains available for supported native apps regardless of browser extension support.
- **Root cause:** No Firefox/Safari extension package or native host registration integration exists.
- **Files:** `commercial/browser-extension/manifest.json`, `commercial/native-messaging/*`, package/build configuration.
- **Correction:** Keep unsupported browser claims out of acceptance until dedicated packages/registrations exist; continue testing native AX separately.
- **Dependencies:** Browser platform packaging and vendor API compatibility.
- **Acceptance:** If added later, use isolated profiles, local fixture, exact host origins and live observation/action/cancellation.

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
