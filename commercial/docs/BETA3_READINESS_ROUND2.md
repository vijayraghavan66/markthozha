# Beta 3 — production readiness, round 2

Base: `a583022`. Evidence categories: **I** = implemented in source, **S** = simulated/unit validation, **L** = live validation (none this round — managed host), **U** = unresolved.

## Defects addressed

| # | Sev | Defect | Location | Resolution | Evidence |
|---|---|---|---|---|---|
| R1 | High | Built-in WKWebView voice actions had no cancellation states; a barge-in after a page action started was silently treated as cancelled. | `AppModel.swift` `.interrupted`, `browser_control` handler | New `InProcessActionLedger` (same `CommandState` enum as the Chrome broker). Commit boundary immediately before `browserControl`; cancel-before-commit → `cancelledBeforeExecution`; after → `cancelRequested` → `completedAfterCancelRequest` / `outcomeUncertain`. Tool result carries `cancellation` + note; model is told an in-flight action may have taken effect. | I, S (`InProcessActionLedgerTests` 5/5) |
| R2 | High | Predictive preparation was almost never consumed: the model paraphrases the utterance, and `takePrepared` required a suffix match. | `ContextPipeline.takePrepared` | Word-set containment match, plus `preparationMisses` counter and a `thozha.predict` log line (counts only, no text) at each resolve. Different target is still refused. | I, S (new test) |
| R3 | High | Cancelled or blocked autonomous tasks that had already executed steps were reported as plain "cancelled"/"blocked". | `CoreLoopDriver.run` | `PartialExecution` wording: cancel after steps → `unverified` with "N steps had already run … not undone"; blockers are annotated. | I, S (`PartialExecutionTests` 3/3) |
| R4 | Medium | Coding sub-task wait loop had no ceiling and spun forever if the child record vanished. | `AppModel+Beta2.swift` coding step | 45-minute ceiling (cancels the child, reports partial changes may exist); missing record → explicit unknown-outcome failure after 5 polls. | I |
| R5 | Medium | OpenAI was absent from onboarding, and a saved OpenAI key was never counted as a fallback planner, so voice could say "no planner" when one existed. | `OnboardingStages.swift`, `AppModel+ProviderHealth.swift` | Optional, skippable OpenAI key in the Reasoning step (validated by the no-charge models-list call before Keychain storage). Health refresh validates a stored key; only a verified key counts in `planningUnavailableResult`. | I |
| R6 | Medium | Native-messaging socket accepted any connecting process permitted by file mode; accept errors could hot-spin. | `NativeMessagingServer.acceptLoop` | `getpeereid` same-UID check; 50 ms backoff on non-EINTR accept errors. | I |

## Readiness matrix

| Capability | I | S | L | Notes |
|---|---|---|---|---|
| Unified cancellation states (Chrome + WKWebView) | ✓ | ✓ | — | WKWebView page actions are synchronous JS; cancel cannot interrupt one mid-call. |
| Prepared-reference reuse | ✓ | ✓ | — | Real hit rate visible in `thozha.predict` logs on an eligible Mac. |
| Truthful partial-execution reporting | ✓ | ✓ | — | |
| Planner routing: Gemini → OpenAI (verified) → Ollama → refuse truthfully | ✓ | ✓ (existing `ProviderRecoveryTests`) | — | OpenAI path unit-tested only via existing provider tests. |
| Optional OpenAI onboarding | ✓ | — | — | UI not exercised (no launch on managed host). |
| Native-messaging peer check | ✓ | — | — | Existing native-messaging tests unchanged. |

## Regression (this checkpoint)
- Swift `swift test`: 913 tests, 0 failures.
- Rust `cargo test --release`: 29 passed.
- Browser extension: 38 Node tests + 4 Python tests pass.

## Not done / unresolved (U)
- Full line-by-line review of `AppModel.swift` (~3,900 lines): only the voice tool dispatch, interruption, setup verification and coding-wait paths were reviewed. 20 unstructured `Task { @MainActor }` blocks remain; they guard on `voiceGeneration` but are not individually cancellable.
- Audio pipeline: no change. Speech-end time still not observable (Gemini does not expose it); no client VAD added.
- Credential/permission audit limited to the native-messaging socket and key-validation paths.
- No live acceptance of any item (managed host; no install, launch, microphone or provider calls).
