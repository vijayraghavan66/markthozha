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
