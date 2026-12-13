# Commercial capability ownership ledger

Updated 13 December 2026 from source, Git history, documentation and committed evidence only. This is an ownership and release-gate ledger, not a claim that the product is stable.

## Current environment and repository

- Checkout: `codex/commercial-integration` at `ff2aa0b4e5caf7caedf68b5b9689920bf6e09d81`. The same commit is recorded by `markthozha/codex/commercial-integration` and `markthozha/commercial/foundation`; `origin` is the upstream `FatihMakes/Mark-LVIII` remote and is not a publication target.
- The current tree contains an untracked `commercial/.build/`; preserve it unless its owner authorizes cleanup. Personal source, branches and app are outside this ledger's changes.
- This Mac is enrolled in DEP and user-approved MDM; the profile inventory identifies managed endpoint security. Per the master directive, active computer-control, keyboard, screenshot, voice and flagged-executable acceptance must not run here. Continue source review and permitted non-invasive work; defer such acceptance to a personal or explicitly authorized isolated environment. No authorization to bypass controls is implied.
- `ff2aa0b` adds evidence documents only. Its signed-app results refer to build `533d10f`; it is not a new binary build. Evidence: `evidence/signed-app-clicks-533d10f.json`, `evidence/signed-app-folders-533d10f.json`.
- The latest implementation evidence before that is `98cf39f` (adaptive recovery, cross-app opening and key events). This ledger does not independently reproduce those runs.

## Status vocabulary

- **NOT STARTED** — no implementation identified in inspected sources.
- **IMPLEMENTED** — implementation exists; required behavior lacks sufficient verification.
- **UNIT VERIFIED** — automated unit tests cover the behavior; this alone is not integration evidence.
- **INTEGRATION VERIFIED** — a committed harness exercised the shared production path with an independent check.
- **SIGNED APP VERIFIED** — evidence identifies and tests the exact signed app build.
- **HUMAN ACCEPTED** — explicit user acceptance evidence exists.
- **FAILED** — evidence records an unsuccessful required case.
- **BLOCKED** — cannot safely complete in the current environment or an external prerequisite is absent.

Each row reports the highest supported evidence level and the remaining release gap. Status applies only to the named behavior and evidence, not the entire subsystem.

## Capability ledger

| Capability | State | Current implementation / evidence | Owner | Release gap / next safe action |
|---|---|---|---|---|
| Native Swift app, official build-only pipeline | IMPLEMENTED | `commercial/tools/build_preview.sh`; evidence identifies locally signed `533d10f` and earlier builds | Release engineering | Rebuild from clean reviewed commit; bundle audit and exact-binary acceptance in authorized environment. No Developer ID/notarization. |
| Natural-language routing and ordinary chat | INTEGRATION VERIFIED | C3 evidence reports 10/10 routes incl. Tanglish (`evidence/c3-live-acceptance.json`); 13/13 parity plus held-out desktop cases are documented at ff2 | Intelligence | Evidence is historical and mixed across builds. Need comparable, held-out conversational and task scenarios against Personal. |
| Deterministic local fast paths | SIGNED APP VERIFIED | `LocalIntent`, `FolderResolver`; 13/13 parity/unseen and signed Finder/click evidence refer to `533d10f` | Computer intelligence | First polluted run failed 3 Finder cases due stale windows. Harness isolation/repeatability not complete; active checks blocked on this managed Mac. |
| General objective planning and adaptive recovery | IMPLEMENTED | `ObjectiveEngine`, `ModelPlanner`, `ExecutionHistory`, `ExecutionLearning`; `98cf39f` committed tests and recovery evidence | Reasoning/execution | No current signed-app evidence at ff2; parity evidence includes unverified tasks. Compare median/p95 and held-out objectives in authorized environment. |
| Independent desktop outcome verification | INTEGRATION VERIFIED | Signed click evidence independently checks page title; folder evidence checks Finder target. `ff2` docs point to build `533d10f` | Verification | Narrow scenarios only; formatting, cross-app, repeats and unfamiliar objectives need independent postconditions. |
| Native Accessibility and browser control | SIGNED APP VERIFIED | `signed-app-clicks-533d10f.json`; `signed-app-folders-533d10f.json`; earlier Safari fixture in `cb425ad-failure-regression.json` | Computer/browser | Dia, current Safari automation settings, visual fallback and more app classes remain untested. MDM prohibits active testing here. |
| Browser page fetch / SSRF defenses | IMPLEMENTED | `Browser.swift` pinned-address implementation and example.com fixture documented in prior integration ledger | Security/browser | Redirects rejected; DNS resolution unbounded; curl dependency and address classification need independent audit. Do not use for active browsing acceptance here. |
| Gemini Live transport | UNIT VERIFIED | `LiveSession.swift` fake-socket tests cover setup gating, ordering, failures, resumption and cancellation | Voice | No real provider or microphone acceptance at ff2; native audio quality, barge-in, reconnect and multilingual speech remain unverified. Hardware acceptance blocked here. |
| Voice preferences / language routing | IMPLEMENTED | Voice catalog, `set_voice`, persona config and Live route declarations | Voice | Actual English/Tamil/Tanglish speech, voice selection and persistence need authorized human acceptance. Synthetic tests are not microphone acceptance. |
| Voice during background tasks and spoken outcomes | IMPLEMENTED | Task result ownership and queued announcement logic in AppModel; historical synthetic overlap evidence | Voice/task lifecycle | No exact signed-app human acceptance of simultaneous conversation and spoken result; cancellation must report truthfully. |
| Dynamic Island and Mini Thozha | IMPLEMENTED | Native Island and workspace code; earlier `c23` geometry evidence | UI | Current signed-app visual states, clipping, hover, multi-display, reduced motion and real task states not comprehensively verified. Human visual check needed in authorized environment. |
| Pointer modes: show, guide, explain, execute | IMPLEMENTED | Native helper, bridge and setup demo; protocol smoke test in prior ledger | Pointer | No complete signed-app visual/real-user acceptance for all four modes, target accuracy, multi-display or Guide completion. Active input blocked here. |
| Conversations and task ownership | UNIT VERIFIED | Conversation/task stores, ownership tests and historical concurrent supervisor evidence | Product/task lifecycle | Current signed UI, concurrent voice, conversation switching and restart ownership need revalidation. |
| Memory and global instructions | UNIT VERIFIED | Memory store, review/revoke/versioning and agent context paths; extensive implementation ledger references | Memory/privacy | Cross-conversation isolation and exact current signed-app behavior need current integration evidence. Ensure active sessions refresh context only at safe boundaries. |
| Teach Mode and reusable skills | UNIT VERIFIED | `DemoRecorder`, `Skills`; prior focused test evidence; current recorder drops secure input | Learning | Real human demonstration and replay are unverified; UI is not a substitute for an authorized demo. |
| Background supervisor and artifacts | INTEGRATION VERIFIED | Concurrent supervisor evidence in the implementation ledger; bounded artifact inspection and honest unverified status | Agents | Objective-specific verification is still not generic; parallel workers, cancellation and restart recovery require more signed-path acceptance. |
| Genuine coding agent | IMPLEMENTED | `CodingAgent.swift`, isolated verifier, workspace locks, repair loop; `3e80aa1-coding-agent.md` and `coding-selfheal-863682e.json` | Coding intelligence | Evidence is historical; rerun build/test repair, cancellation and resume against disposable repos on authorized environment. Claude/API paths incomplete. |
| Persistence and task recovery | UNIT VERIFIED | Corrupt-read protection, surfaced save failure, checkpoint safety tests | Persistence | Real crash/disk-failure recovery and current app restart behavior not verified. |
| Backup and restore | UNIT VERIFIED | `BackupArchive`, CLI and `BACKUP.md`; disposable roundtrip recorded | Distribution/data | Plaintext, unauthenticated, development-only, not bundled/UI-integrated; clean-machine migration and version compatibility absent. |
| Sandbox licensing | UNIT VERIFIED | Ed25519 sandbox issuer, bounds and key overwrite tests | Commercial infrastructure | Production public key, device enforcement, revocation and payment are absent. Build script blocks commercial edition. |
| Payments and purchase lifecycle | NOT STARTED | No provider adapter/webhook/durable idempotent event consumer recorded | Commercial infrastructure | Requires provider choice and external authorization; no live services or accounts. |
| Update, rollback and clean install | IMPLEMENTED | Runbook and local bundle pipeline | Release engineering | No supported production updater, notarized installer or clean-machine migration evidence. |
| SBOM / provenance | UNIT VERIFIED | `provenance_check.py`, SBOM and `PROVENANCE.md` | Security/provenance | Textual similarity gate is not clean-room or legal clearance; independent provenance/legal review remains open. |
| Security / privacy boundary | IMPLEMENTED | Central authorization, provider boundary, sensitive-app exclusion and workspace safeguards described in source and prior ledger | Security | Independent review outstanding; MDM bars active testing here. Do not inspect company/client data or weaken endpoint controls. |
| Performance vs Personal 5.5.1 | FAILED | Personal reference 14 s median is recorded; historical parity timing is not a comparable broad benchmark. Recent desktop cases include 10–15 s planner latency and a 25.8 s repeated objective | Performance | Controlled equivalent objectives, median/p95, success rate and resource profiles required on authorized environment. No superiority claim. |
| Extended stability / resource soak | BLOCKED | Historical short observations only; no completed soak evidence identified at ff2 | Stability/QA | Run measured duration only in authorized isolated environment; test restart, network loss, task recovery and resource growth. |
| Commercial/legal release gate | BLOCKED | `RELEASE-BLOCKERS.md`, `LICENSING-MATRIX.md` | Product owner/counsel | Clean-room/IP, employment, provider terms, Apple Developer ID/notarization, production licensing/payment and explicit launch approval unresolved. |

## Immediate safe sequence

1. Continue source-only review and repair test-harness design without invoking computer-control, keyboard, screenshot, voice, provider or flagged executables on this MDM-enrolled Mac.
2. Update this ledger whenever implementation or evidence changes; point each claim to a commit/build and independent artifact.
3. Move active acceptance to a personally owned or explicitly authorized isolated environment. Start with reproducible disposable fixtures and record failed first runs.
4. Complete matched Personal/Commercial benchmarks, signed-app voice/UI acceptance, coding-agent scenarios, stability soak and independent security review before changing the release verdict.
5. Keep the project classified as an intermediate checkpoint until every mandatory release gate is evidenced; legal and commercial authorization remains separate from technical readiness.

## 13 December source audit addendum

- `profiles status -type enrollment` reports DEP enrollment and user-approved MDM; the device profile inventory includes managed endpoint security. Active acceptance stays blocked on this host. No MDM or endpoint setting was changed.
- Repository filename/content searches found no `calcobs`, `keyprobe`, or standalone executable `kc`, and no documentation in the inspected Commercial paths explaining those reported tools. The name `kc` does appear as ordinary Keychain local-variable/service text. Their prior activity remains unresolved; no broad system-log search or execution was performed. Preserve external evidence.
- `DemoRecorder` previously registered a global key-down monitor during Teach Mode. It did not read key characters, but the new directive prohibits global keyboard monitoring. The monitor and key callback were removed. Teach Mode continues capturing click/menu semantics; typing steps cannot be learned from demonstrations until a scoped alternative is designed.
- Personal tag `v5.5.1` resolves to `b6069c5`; historical source commits `4750063` and `102c1d4` exist. `ff2aa0b` is docs-only evidence for `533d10f`, not a rebuilt binary. Active app/voice status was not probed on the managed endpoint.
- Source-only parity review found substantial native objective recovery and a real isolated coding-agent path. There is still no single capability registry/router: deterministic intents, planner, browser, coding and agents enter through separate AppModel paths. TieredPlanner exists but defaults off and has zero budget. Do not enable paid fast planning silently.
- Automated tests were not run in this addendum: test targets include subprocess and CLI integration fixtures. A source audit of each test before selecting a safe subset is required; active endpoint-control tests remain prohibited on this host.

## Phase 2 implementation update — 13 December 2026

- `ObjectiveEngine`: removed action-dispatch-based success for text already present before the objective. Same-state typing remains unverified unless a new observed effect proves it. State: UNIT VERIFIED by the targeted VerificationTests and seven objective-focused cases; desktop acceptance blocked on MDM host.
- Task/coding lifecycle: CodingAgent now requires an atomic, durable queued→running claim before provider/workspace dispatch. Failed persistence and duplicate dispatch do not launch a second provider call. State: UNIT VERIFIED using temporary fixtures and injected persistence failure; real provider acceptance deferred.
- Browser fetch: resolver runs in a bounded system subprocess, rejects an answer set containing any non-public IP, pins the public destination, disables redirects/proxies, and no longer logs free-form curl diagnostics. State: UNIT VERIFIED for address and resolver parsing; DNS timeout, TLS, redirects and public network fixtures are not actively tested here.
- Teach Mode: global keyboard and mouse monitors and Accessibility observers are removed. Workflows are created explicitly from a user-entered application plus semantic action rows; text values are placeholders, and every draft remains proposed until reviewed/approved. State: UNIT VERIFIED for draft validation/parameterization; UI acceptance and human replay deferred.
- Selected safe test run: `swift test --scratch-path /tmp/thozha-phase2-tests --filter 'BrowserTests|CodingAgentTests|VerificationTests|SkillTests'` passed 22 tests. This subset used unit/fake/temp fixtures, not active app/provider hardware acceptance.
- `python3 commercial/tools/provenance_check.py` passed for 102 Swift files and zero third-party packages; SBOM was refreshed as part of the gate.
- This does not close Gate A. General capability routing, memory behavior parity, coding provider execution, Dynamic Island geometry and resource measurements, stability soak, matched Personal benchmarks, and authorized signed-app acceptance remain open. Gate B remains independently blocked as recorded in `RELEASE-BLOCKERS.md`.

## Unified router and Chrome companion — 13 December 2026

- Added a deterministic `CapabilityRouter` covering conversation, native, desktop, browser extension/native fallback, coding, background tasks, guidance, sensitivity, permissions and approval stops. Five unit tests pass. AppModel now performs router preflight for text and voice dispatch, but live availability is currently hardcoded with the extension disconnected; this is not yet the final runtime capability registry.
- Added an MV3 extension source package with `activeTab`, `scripting` and `nativeMessaging` only; bounded visible DOM observation, sensitive-field exclusion, per-observation target IDs, explicit popup actions, state-change reporting, URL query/fragment stripping, protocol tests and manifest validator. Three Node protocol tests and manifest validation pass. No Chrome extension runtime was loaded.
- Added a native messaging host executable/template with bounded v1 framing, schema validation, owned Unix-socket checks and matching request/response IDs. Three offline protocol tests pass; the host refuses operation when the app socket is absent.
- **End-to-end browser integration is not implemented yet.** The native app has no Unix-socket server, pairing code UI/state or task/progress relay. Pairing cannot complete and AppModel cannot dispatch a browser task to the extension. Do not describe the popup/manual diagnostic as a working Thozha browser executor.
- Chrome is installed, but the host is DEP/MDM managed and effective Chrome policies force-install organization extensions and disable sync. No unpacked extension was installed and no browser profile/tab was accessed. Installation, pairing and browser acceptance remain BLOCKED pending an authorized isolated environment and exact extension-ID allowlisting.
- No provider credentials are included in the extension. The host template has no wildcard origin. Dia compatibility and end-to-end Chrome task performance remain untested.

## Pairing service follow-up — 13 December 2026

- App-side per-user AF_UNIX server is now started by normal AppModel initialization and stopped at app termination. Socket path is owner-checked, directory is private, socket is mode 0600, frames are bounded, and I/O has timeouts.
- Settings → Browser companion now offers a five-minute single-use 8-digit pairing code with five-attempt lockout, paired-state display and unpair. Protocol tests cover invalid fields, request ID echo and unsupported/unpaired calls; pairing-state tests cover expiry, one-use and attempt exhaustion.
- Pairing does not enable browser task dispatch: operation handler intentionally returns unsupported, and AppModel keeps the extension capability disconnected. Native host remains unregistered; no Chrome profile was changed. Extension manual active-tab Inspect and click are not native objective orchestration.
- The browser extension package has 3 Node protocol tests, Manifest V3 validation and JavaScript syntax checks; the app-side selected suite passed 9 tests. Provenance gate passed for 109 Swift files and SBOM was refreshed.

## Native-to-Chrome task relay — source integration update

- The native host now supports a persistent Chrome `connectNative` port and correlated `poll`/`complete` commands with bounded nested JSON and structured errors. The app broker queues one observe/act command at a time, correlates task+command IDs, times out commands after 30 seconds, and sends cancellation to the worker.
- `BrowserExtensionEnvironment` adapts extension observations and actions to the existing `DesktopEnvironment`; `startBrowserExtension` runs the shared `ObjectiveEngine`/`ModelPlanner` and records the final task state. Browser capability is considered available only when pairing is persisted and the extension has polled within the last ten seconds. Deterministic local browser operations retain their native fast path.
- Pairing UI and owner-only socket server are wired into normal app startup; unpair cancels browser tasks. Pairing is single-use/expiring/attempt-limited; Chrome's native-host allowlist must contain the exact extension ID.
- Safe software tests now pass: 15 Swift tests for broker, adapter, protocol, pairing and router; 5 native-host framing/schema tests; 4 Node protocol tests; manifest and JS syntax validation. These use fakes/fixtures, not an installed extension or browser runtime.
- No Chrome extension was installed or paired on this MDM-managed host. Popup diagnostics, real native host registration, live browser API behavior, actual task progress/cancellation, malicious page resistance, Dia support and browser-vs-native latency remain unverified. The browser task operation loop is source-connected through ObjectiveEngine, but the end-to-end release gate still requires authorized real-browser acceptance.
- Follow-up to the browser relay: app-originated poll/complete commands now use typed bounded JSON, command correlation, a 30-second broker timeout, task cancellation propagation and progress snapshots from TaskStore. `BrowserExtensionEnvironment` adapts DOM observations and actions to the shared `DesktopEnvironment`; AppModel runs the existing ObjectiveEngine/ModelPlanner for paired, recently polled Chrome.
- Simulated browser integration verifies observe→press→reobserve through the shared ObjectiveEngine and confirms a changed outcome. Selected 16 Swift bridge/router/adapter tests pass, plus 4 Node protocol tests, 5 native-host framing/schema tests, and manifest/syntax checks. These do not exercise Chrome APIs or a real signed application.
- Remaining extension gaps: app-pairing and native socket have not been run in the packaged app; no Chrome registration/profile installation; no live extension ID allowlist; no actual browser API task; active-tab-only executor; form values intentionally omitted, which may leave some tasks unverified; no Dia compatibility evidence. Do not mark browser capability end-to-end verified.
- Chrome objectives now include verified HTTP(S) navigation through the extension's active-tab API; the ObjectiveEngine accepts `navigate` only for credential-free HTTP(S) URLs and re-observes the tab afterward. This path has simulator coverage for ObjectiveEngine observe/action effects and schema coverage for URL rejection; no Chrome runtime or real navigation was performed.

## Browser task execution adapter — 13 December 2026

- Added `BrowserCommandBroker` with bounded queue, correlated completions, 30-second timeouts, cancellation tombstones and worker cancel commands. Added `BrowserExtensionEnvironment` as a `DesktopEnvironment` adapter so the existing ObjectiveEngine and ModelPlanner own browser reasoning, re-observation, verification and recovery.
- AppModel dispatch now starts the shared objective engine when the router selects a paired/recently polling extension. Deterministic local browser requests keep the native fast path. Task state is durably created before dispatch, progress events omit page labels/text, final status is owned by the originating conversation, and cancellation is restricted to active browser-role tasks.
- Chrome navigation is now a bounded HTTP(S)-only `navigate` action, verified against the tab API result and followed by a fresh observation. Credential-bearing and non-HTTP URLs fail schema validation.
- Simulated browser adapter + ObjectiveEngine proved a changing fixture state and reported verified; command correlation, numeric tab IDs, document identity, cancellation and URL validation are unit covered. Selected Swift tests: 18 passed. Node extension tests: 5 passed. Native-host framing/schema tests: 5 passed. No Chrome runtime, app socket runtime or browser profile was exercised.
- Current release status: source-level integrated path exists; end-to-end remains BLOCKED on this MDM-managed Mac. Chrome extension installation/allowlisting, pairing in the exact built app, multi-step Chrome behavior, actual page navigation, malicious-page testing and performance comparison remain required in an authorized environment.
