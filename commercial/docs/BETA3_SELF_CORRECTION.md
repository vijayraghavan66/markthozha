# Beta 3 — Autonomous self-correction (production architecture and audit)

Evidence level for everything below: **source + automated tests running the real `ObjectiveEngine.run`**
with deterministic scripted apps and planners. **No live verification** was performed (managed Mac:
desktop automation, screenshots and microphone are not authorized here).

## Architecture (one engine, no parallel recovery engine)

`ObjectiveEngine.run` (`ThozhaCore/Objective.swift`) remains the single execution loop. Self-correction is
layered into its existing boundaries using `ThozhaCore/SelfCorrection.swift`:

| Boundary in `run` | What happens |
|---|---|
| Round start (fresh observation) | Focus check against the run's *focus anchor* (moves only with a verified `open_app`); wrong front app → re-activate target once, re-observe, never act in the wrong app. Previous round's failure is diagnosed (`FailureDiagnoser`) against this fresh observation and recorded in `RecoveryMemory`; `RecoveryBudget` may stop with an explanation. |
| Planning | `RecoveryMemory.plannerContext()` (verified steps, remaining objectives, failed approaches, latest diagnosis) is added to the planner context. A revised plan is validated by `PlanRevisionCheck`: retrying an approach that already failed on the *same screen fingerprint*, or redoing a verified consequential step, is rejected back to the planner (bounded). A plan arriving after cancellation is discarded. |
| Dispatch failure | `InteractionStrategy` chain, only after proven non-delivery: fresh AX rebind → unique enabled same-named menu → **safe visual targeting** (now part of the chain: policy re-checked, never when approval is required, bounded by `maxVisualRecoveryCalls`). Possibly-delivered errors never switch method. |
| Post-dispatch | Cancellation immediately after an accepted dispatch records `cancelled` and stops (never replayed, never success). |
| Verification | `OutcomeVerifier` structural AX evidence; contradictions (Thozha frontmost, app quit) and new error dialogs mark the step `unverified` with `contradicted:` evidence. `OutcomeAssessor` provides the five-way verdict (verified success / verified failure / contradicted / unknown / blocked) for UI and file evidence (mtime strictly after start, bytes changed, required text). OCR, planner confidence and dispatch never prove success. |
| Finish | Recovery memory (with stop reason) is returned on `ObjectiveResult.recovery`. |

Persistence: `AppModel.startObjective` sets `engine.onRecoveryMemory`, writing a sanitized
`ComputerObjectiveCheckpoint` (verified + uncertain steps, `recovery` memory) on every change.
Restart/resume goes through the existing `ComputerResume.prepare` gate (fresh observation →
`ObjectiveRecoveryPolicy.decide` → atomic claim) and seeds the new engine with the restored memory.

## Failure classification (`FailureKind`)
stale_reference, missing_control, disabled_control, unexpected_dialog, wrong_application,
app_state_changed, provider_failure, permission_failure (non-recoverable → stop), wrong_strategy,
contradicted_postcondition, uncertain_outcome, no_progress. Fresh-observation evidence (app quit,
wrong front app, new dialog) outranks the raw signal. Only approach-level kinds blacklist an approach.

## Recovery memory (bounded, sanitized)
Failed approaches ≤24 (action|target signature + screen fingerprint), diagnoses ≤16, verified ≤40,
uncertain ≤40, remaining ≤8, app state summary (app — window). Labels redacted and truncated;
typed text, field values and screen content are never stored (tested).

## Budgets
`RecoveryBudget`: ≤5 replans, ≤3 failures of the same kind, ≤2 rejected revisions; plus the existing
planner-call, step, time, consecutive-failure and screen-state loop limits. Every stop carries a reason.

## Requirement audit
| # | Requirement | Status |
|---|---|---|
| 1 | Build on existing engine, no secondary engine | Implemented and automatically tested |
| 2 | Structured failure classification (11 classes) | Implemented and automatically tested (`testDiagnoserClassifiesAllFailureKindsFromEvidence` + engine runs) |
| 3 | Dynamic strategy: AX, keyboard, menu, visual, app capability | AX/menu/visual chain and planner-driven keyboard alternative: implemented and tested. App-specific capabilities: reachable only via existing planner actions (no new capability added) — partially |
| 3 | Recheck permission/target/policy before each alternative | Implemented (policy per alternative; rebind requires same role+label; same app) and tested |
| 4 | Objective-level replanning from verified checkpoint | Implemented and tested (incorrect initial plan, restart resume) |
| 5 | Recovery memory, persisted, sanitized | Implemented and tested; AppModel persistence wiring compiled, not live-verified |
| 6 | Five-way verification incl. file evidence | Implemented and tested; `assessFile` is available but the engine's file proofs still use the existing `fileWrittenForRun` (equivalent rules) |
| 7 | Bounded recovery, cancellation, late-action prevention | Implemented and tested |
| 8 | Production-path integration tests (16 scenarios) | `SelfCorrectionIntegrationTests` — 20 tests, all through `ObjectiveEngine.run` except 3 classifier/memory/assessor units. Permission failure is tested at diagnosis/budget level, not via an engine run |
| 9 | Live verification / 100-task benchmark | Externally blocked (managed Mac, no authorization) |
