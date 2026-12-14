# Thozha Commercial beta issue register

Updated: 14 December 2026 · Branch `codex/commercial-integration` · Audited base `f76aae2`

This register consolidates the read-only audit and live checks in this session. It distinguishes confirmed source/runtime defects from capability gaps, untested behavior, and external gates. Credential values are never included. The running Preview and the user's data are preserved; the existing development credential file is owner-only and remains untouched.

## Open implementation issues

### CRED-001 — Existing development Gemini key is not selected by normal Preview

- **Severity / status:** P1 · Confirmed; isolated credential-path and non-overwriting migration fixes implemented, live migration/runtime retest pending
- **Affected capability:** Gemini reasoning and Live voice
- **Reproduction:** Normal Preview starts with the default Keychain backend; diagnostics show `Gemini key: missing`. The protected `credentials.dev.json` contains a `gemini` account, but `CredentialBackend.requested` is false unless `THOZHA_DEV_CREDENTIALS=1` or the explicit bundle preference is set.
- **Expected / actual:** Preserve existing credentials while making the authorized Gemini account usable. The normal installed Preview ignores the development store and has no Gemini Keychain item available to its session.
- **Root cause:** `CredentialBackend.make` selects one backend; it does not silently fall back from Keychain to plaintext JSON. This is intentional security behavior, but there is no safe non-overwriting migration route available while Keychain mode is active.
- **Evidence:** Runtime diagnostics on f76 Preview reported `Gemini key: missing`; `CredentialBackend.requested` was false (`devCredentialStore` unset). The existing file has `credentials.gemini`; only metadata, account names, and permissions were inspected. No value was printed or copied.
- **Files:** `commercial/app/Sources/ThozhaCore/DevelopmentSecretStore.swift`, `Keychain.swift`, `commercial/app/Sources/ThozhaPreview/AppModel.swift`, `SetupViews.swift`.
- **Correction:** Added `THOZHA_DEV_CREDENTIALS_HOME`, honored only with explicit Preview development-store opt-in, so disposable task data can remain under `/tmp` while the credential is read in place. Added a Keychain migration path that only inserts when the account is absent, never prints values, never enables plaintext runtime by default, and retains the source JSON. Normal and commercial Preview remain Keychain-backed. Added a non-generation “Verify saved key” action for the model catalog endpoint.
- **Dependencies:** Keychain item availability and any macOS access approval.
- **Acceptance:** Focused credential tests pass. Live migration reports account names only; an absent `gemini` item is added, an existing item is left unchanged, the dev file is retained, and Preview restarts in Keychain mode and reports key present. The “Verify saved key” action uses `models.list` only; no generation occurs until free-tier and no-charge use are established.

### CRED-002 — Keychain replacement deletes the old item before adding the new one

- **Severity / status:** P1 · Confirmed; source fix implemented, focused and full regression suites pass
- **Affected capability:** Credential saves and development-to-Keychain migration
- **Reproduction:** `KeychainStore.set` calls `delete` then `SecItemAdd`; an add failure leaves no old credential. The migration calls this method unconditionally, so it also replaces a distinct existing Keychain value.
- **Expected / actual:** A failed save preserves the prior credential; migration refuses to overwrite an existing account. Current implementation can lose or replace the prior item.
- **Root cause:** Delete-and-add is used instead of an atomic update or insert-if-absent operation.
- **Files:** `commercial/app/Sources/ThozhaCore/Keychain.swift`, `AppModel.swift`, `CredentialCacheTests.swift`.
- **Correction:** `KeychainStore.set` now uses `SecItemUpdate` with add-on-not-found for explicit user replacement, plus a separate `insertIfAbsent` operation for migration. The development-to-Keychain action reports existing entries unchanged and retains the source file.
- **Dependencies:** macOS Keychain authorization for the installed Preview signing identity.
- **Acceptance:** `CredentialCacheTests.testKeychainInsertIfAbsentDoesNotOverwriteExistingItem` proves duplicate accounts retain their original bytes. Existing round-trip test verifies explicit replacement. Full Swift suite passed 356/356. Injected Keychain failure and live migration remain to verify before closure.

### BROW-001 — Dia browser acceptance task currently rejects the no-key local fixture fast path

- **Severity / status:** P1 · Fix implemented in f76aae2; live retest pending
- **Affected capability:** Paired Dia tasks on the disposable localhost fixture
- **Reproduction:** `ThozhaAcceptance acceptance-run 'Open http://127.0.0.1:18766/ in a new tab'` returned the generic acceptance-request error while diagnostics showed no Gemini key.
- **Expected / actual:** An explicitly authorized, exact-origin local fixture tab open should use the deterministic `tabs.create` path without model generation. The acceptance fixture disabled the direct-URL path, then required Gemini before queuing a task.
- **Root cause:** `startBrowserExtension` sets `directURL = nil` for every `acceptanceFixture` and checks for a Gemini key before task creation.
- **Files:** `commercial/app/Sources/ThozhaPreview/AppModel.swift`, `BrowserExtensionEnvironment.swift`, `ThozhaAcceptance/BrowserAcceptanceClient.swift`.
- **Correction:** Only allow deterministic new-tab creation for credential-free HTTP on `127.0.0.1:18766`; allow acceptance tasks deliberately paused before their first action without a provider.
- **Dependencies:** Dia Native Messaging host must point to the same isolated socket as Preview; localhost fixture server must be running.
- **Acceptance:** On v0.1.6 Dia, create the exact fixture tab, independently verify fixture origin/state, cancel a paused task, verify reconnect, and keep the native host manifest restored afterward. Do not enumerate unrelated tabs.

### AX-001 — Cold Calculator launch exceeded the old readiness gate

- **Severity / status:** P2 · Fix implemented in f76aae2; live Calculator action skipped safely
- **Affected capability:** Native Accessibility application startup
- **Reproduction:** `ThozhaAcceptance axfixture` could launch Calculator but reported its window unreadable after the old 8-second gate. A fresh production AX fixture successfully typed, saved, independently verified, and closed a disposable TextEdit document.
- **Expected / actual:** Wait for the current process's AX window tree; the prior gate trusted a stale `NSRunningApplication.isFinishedLaunching` snapshot.
- **Root cause:** Readiness checked a stale launch object and required its finished flag even when the process's current AX tree became usable.
- **Files:** `commercial/app/Sources/ThozhaAX/AXEnvironment.swift`, `commercial/app/Sources/ThozhaAcceptance/main.swift`.
- **Correction:** Poll a fresh process object and actual AX windows for up to 15 seconds. The acceptance fixture skips Calculator when its restored display is nonzero and terminates only a test-launched process.
- **Dependencies:** Calculator currently restores the user's nonzero `24 × 17 = 408` display; the acceptance fixture must not change that shared state.
- **Acceptance:** Retest AX readiness on a blank Calculator state only when safe; otherwise retain skip evidence and verify native TextEdit typing/saving plus `ObservationPrivacyTests` independently of browser extension tests.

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

### PRIV-001 — Saved memory may cross conversation boundaries

- **Severity / status:** P2 · Suspected privacy/policy mismatch; not a confirmed defect
- **Affected capability:** Provider context and conversation isolation
- **Reproduction:** `MemoryStore` can include nonsensitive global facts/instructions and query-relevant memory from other conversations; this may be intended shared memory.
- **Expected / actual:** Conversation-scoped facts should not leak into unrelated conversations unless the user made them global or approved sharing. Current selection includes reviewed global memory across conversations.
- **Root cause:** Store semantics distinguish local-only/global, but do not use `sourceConversation` for every query-selection decision.
- **Files:** `Memory.swift`, `AppModel.swift`, `ReviewedMemoryTests.swift`.
- **Correction:** Do not alter until intended global-memory behavior is confirmed by existing product policy; add conversation-scope provenance to provider context if needed.
- **Dependencies:** Product policy for global versus conversation-local memory.
- **Acceptance:** Synthetic two-conversation secrets prove local-only facts stay local and only approved/global facts cross context.

### PRIV-002 — Browser sensitive-domain matching uses substrings

- **Severity / status:** P2 · Confirmed overblocking risk; no disclosure reproduced
- **Affected capability:** Browser observation availability
- **Reproduction:** Native `BrowserPrivacyPolicy` tests raw URL/title text with substring matching; an innocent host/title containing a token such as `bank` can be blocked, and user exclusions can match a suffix-like string.
- **Expected / actual:** Sensitive domains should match parsed host boundaries and explicit title signals; current matching can reject unrelated sites.
- **Root cause:** Domain rules mix hostnames and title markers in one raw substring list.
- **Files:** `BrowserPrivacyPolicy.swift`, `commercial/browser-extension/src/protocol.js`, corresponding tests.
- **Correction:** Split host-boundary rules from title phrases; keep native/extension parity and fail closed on malformed URLs.
- **Dependencies:** None.
- **Acceptance:** Positive subdomain tests, false-positive lookalike-domain tests, user exclusion boundary tests, and no sensitive-site collection tests pass on both sides.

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
