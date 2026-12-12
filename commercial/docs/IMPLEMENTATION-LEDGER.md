# Commercial integration ledger

Updated 12 December 2026. This is a continuation record, not a release claim.

- Branch: `codex/commercial-integration`, based on `00545ed` (`commercial/foundation`). Personal, the canonical Preview data, existing alternate bundles and pre-existing worktree changes are to be preserved. The pre-existing changes include `commercial/SBOM.json`, `commercial/.build/`, and `commercial/app/Info.plist`.
- Development uses `commercial/tools/build_preview.sh --build-only`. No incomplete bundle has been installed. A previously built dirty candidate passed strict signing and a Pointer helper protocol smoke test; it did not establish full-app behavior.
- Baseline and acceptance boundaries: see `evidence/codex-forensic-baseline-2026-12-12.md`. The complete matrix is not yet passed.

## In progress

- Voice: real device change recovery, bounded reconnect, diagnostics. Real microphone, Gemini provider, selected voices, interruption and reconnection acceptance are pending.
- Computer and browser: deterministic intent correctness and safe native execution. Real unfamiliar workflows, contextual follow-ups and comparative median/p95 measurements remain pending.
- Pointer: fresh unique target resolution, Explain route, honest guidance verification. Full signed-app visual accuracy, guide-by-human and multi-display tests remain pending.
- Tasks: persistence protection, checkpoint safety and truthful advisory artifact review implemented. Objective-specific independent artifact execution/verification and genuine parallel task execution remain open; simulated or model-only verdicts are not proof.
- Distribution: local-signed development build only. Backup/restore under development. Signed/notarized distribution, updates, sandbox payments, clean-machine test, customer documentation and security review remain open.
- Product parity: onboarding, workspace, memory, Teach Mode, autopilot, proactive routines and stability all require integrated assessment; do not infer parity from the test suite.

## External release gates

Independent provenance/legal and employment-IP review, provider commercial terms, Apple Developer ID/notarization, payment/business decisions, and explicit approval for live launch remain unresolved. Natural-voice and subjective UX acceptance require the user in a consolidated session after independent work.

## Integrated checkpoint validation

- `swift test --scratch-path /tmp/thozha-integration-extended`: 90 tests passed on 12 December. These include simulated persistence, voice transport, local intent, artifact inspection and backup cases; they do not prove live UI/provider operation.
- Official `--build-only` produced a local-signed dirty candidate after the tests; no installation was performed. The provenance script passes after explicitly allowlisting Apple's Darwin module used by the backup utility. Similarity checks do not establish clean-room status.
- The standalone backup executable passed an independent disposable export/inspect/restore round trip and rejected overwriting an existing destination. Backups are plaintext and unauthenticated, the tool is not in the app bundle, and clean-machine migration remains pending.
- The Pointer helper from the previous isolated candidate responded to a requested coordinate and exited cleanly; this is not visual or real-app acceptance.
- During parallel edits an initial integration build was invalidated by a source file changing. The subsequent complete run above passed after agents stopped editing.

## Follow-on validation and open work

- A disposable TextEdit fixture run through `ThozhaAcceptance axfixture` used production Accessibility dispatch to type and save, then independently reread the exact expected file bytes. It made zero provider calls. Calculator was already running and was skipped. This is not an installed Preview test. Two disposable fixture directories and an unmodified TextEdit document from an earlier failed attempt were left in place rather than risking unrelated state.
- Live control messages now wait for setup acceptance; locally queued messages are not evidence of provider receipt. Provider tool-call cancellation is reported without asserting that already submitted work stopped. Task-result voice announcements wait for a completed turn and a quiet check, and remain in the originating chat if they are not spoken; actual interruption behavior remains unverified.
- Sandbox licensing now validates environment and entitlement bounds, and key generation refuses overwrites. Commercial-labeled builds are deliberately blocked while production verification/signing are absent. The sandbox issuer is not a payment system or device/revocation service.
- A later full test run passed 94 tests. Tests, TextEdit fixture, backup fixture and locally signed builds do not establish voice, Pointer visual, browser, installed-app, performance or clean-machine acceptance.
- A read-only bundle audit tool checks the Preview bundle identity, signatures, entitlements, resource hashes and selected forbidden key filenames; this does not prove notarization, clean-room status, runtime behavior or absence of all secrets.
- Payment inspection found no sandbox checkout, webhook endpoint, payment adapter or durable idempotent event consumer. Offline sandbox license signing is not payment infrastructure.
- A fake WebSocket exercises the shared Live transport setup gating, ordering and failures; no live Gemini session or microphone was used in those tests.
- The shared `BrowserReader.fetch` path fetched `https://example.com/` and extracted its current title and body in a no-provider fixture. DNS/TLS behavior was exercised for that one public host; redirect behavior and browser UI remain unverified. Redirects are currently rejected, DNS resolution has no explicit deadline, and proxy-only environments may fail. Address filtering needs independent security review.
- A disposable sandbox issuer fixture verified key permissions, refused key replacement, accepted a valid issued license and returned a nonzero status for an invalid token. Commercial-labeled builds remain blocked; no production licensing or payments are claimed.

## Continued work after c00f421

- Teach/skills changes revalidate current skill status/version and constrain automatic matching; the recorder avoids treating a click as typing and rejects secure-field input. Real human demonstrations and complex input methods remain pending.
- The native Preview has an explicit offline smoke path under development, using a fresh temporary directory and in-memory credentials. It is intended to test the bundled AppModel and stores without connecting a provider or touching Preview data; it is not a voice or UI acceptance test.
- Distribution and setup documentation are now marked as drafts with current limitations. No notarized installer, updater or production payment system is represented as complete.
- After the continued changes, `swift test --scratch-path /tmp/thozha-integration-extended` passed 104 tests. The official build-only pipeline produced an isolated local-signed `c00f421-dirty` bundle, and the read-only bundle audit passed with no failures and correctly reported no Apple Team ID.
- The exact bundled executable ran `--offline-smoke` with a newly generated temporary data directory and in-memory secrets. Conversation and task reload checks and bundled Pointer presence passed; process exit was zero. macOS emitted a `sandbox_extension_issue_file_to_process` warning on launch. This test does not exercise the workspace UI, microphone, Gemini, Pointer display, or installed app.
- Live transport now tests partial-frame termination, local end-marker completion, stale callbacks and resumption-handle retention using a fake socket; this is not a real provider test.

## Takeover from af9d842 — 12 December 2026

- Actual checkout was `codex/commercial-integration` at `af9d842`; its remote matched. `markthozha/commercial/foundation` was still `00545ed`. Codex's three newer commits and its pending backup, transport accounting, objective-proof, Pointer and regression-test changes were preserved. The pending SBOM modification, `commercial/.build/` cache and unused `commercial/app/Info.plist` were left untouched. Codex processes were present; the inspected CLI processes did not have this repository as their working directory. That is not proof all Codex sessions were inactive.
- Neither canonical Preview path existed; no Preview process was observed. The numbered alternate bundle and Personal were left alone. There were no subagents available in this session.
- Native launch now uses Launch Services without an Accessibility gate for launch-only requests; desktop observation still requires Accessibility and checks readiness. Removed a fixed pre-objective wait. Browser navigation verifies the structured destination rather than searching for the host as a substring, and an unconfirmed destination or Finder folder no longer reports success. Browser tab operations still need independent verification and real Automation acceptance.
- Pointer dismissals now invalidate stale timers across new presentations; a delayed hide does not launch a helper. Explain rejects malformed brace ranges instead of trapping. The app stops its helper on termination. This does not establish visible overlays or all four modes in the app.
- Spoken outcomes now schedule a bounded quiet check even if the user does not speak again; only the originating current conversation can deliver the result. Chat remains the durable record, and local queue acceptance does not prove speech. Submission is no longer described as an already-started agent.
- Baseline: 107 Swift tests. After integration: 108 Swift tests and 3 bundle-audit tests passed. The signed development bundle passed the read-only audit, three bundled offline AppModel launches, and a standalone Pointer `ready`/`arrived` protocol probe. The real TextEdit fixture typed and saved a disposable document with exact file content verified and zero model calls. Calculator was skipped because it was already running. Public HTTPS fetch returned expected content from example.com; this is not Safari Automation acceptance.
- Next gate: run an isolated signed Preview through disposable browser, desktop, Pointer and task fixtures, then one consolidated voice/UI/permission session. End-to-end timing, natural Gemini audio, Island rendering, device changes, visual Pointer evidence, genuine concurrent agents, comparison to Personal, extended stability, clean-machine distribution, secure updates and sandbox payments remain open. Do not install or distribute on the strength of offline smoke tests alone.

## Signed UI and helper integration after 3f8d96a

- Fixed duplicate Island display-change observers and cleaned up the observer, panel and event monitors at shutdown. Serialized microphone sink/sensitivity access with the audio callback; speaker echo cancellation is unchanged. Desktop app context now stays within its originating conversation in memory; this does not establish persistent objective replay or contextual accuracy.
- Pointer stdout now handles fragmented JSON lines and ignores stale process output. Click feedback is tied to the accepted Accessibility press and its target coordinates, not the cursor's in-flight location. The signed Preview's `--ui-lifecycle-smoke` runs its real workspace and Island with disposable state, synthetic levels, and its own bundled Pointer helper. It checks one rebuild per notification, observer removal, clean termination and arrival at a point inside the fixture window. It does not verify human-visible rendering, click appearance, or any of the four real Pointer routes.
- Official isolated build and read-only mounted DMG passed strict deep verification and the bundle audit using the existing local certificate (no Apple Team ID). 108 Swift and three bundle audit tests passed. Fifteen final signed UI fixture launches passed (300 display rebuilds and 1,200 synthetic level updates); no new report or surviving helper was observed in the 12-run batch. This is not extended interactive or audio-device stability evidence. The historical helper report was a code-signing invalid page, distinct from the historical SwiftUI Preview crash.
- Neither canonical Preview bundle existed at baseline. No candidate was installed; offline fixtures opened neither credentials nor microphone and did not touch existing state. Natural Gemini speech and glow, Safari/YouTube Automation, contextual desktop outcomes and performance, visible Pointer modes, concurrent real providers and spoken results all remain acceptance gates. Teach demonstrations, durable Autopilot behavior, product site, updater, payment integration, production licensing and external clearance are not complete.
