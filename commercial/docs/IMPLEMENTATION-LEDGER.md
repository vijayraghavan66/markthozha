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
