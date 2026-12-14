# Agent execution loops & structured tool execution — research notes

Read-only study of four agent runtimes vs. Thozha's `ObjectiveEngine` / Live tool path.
Revisions are cloned HEADs; every claim was read from source. No code was executed.

## 1. What was inspected

### software-agent-sdk (OpenHands SDK) — `07323dd5b1dcac3e1ac2b0e69f75ecd9b5913279`, MIT

- `openhands-sdk/openhands/sdk/agent/agent.py:254-539` — `_ActionBatch`, the per-turn batch lifecycle. `_truncate_at_finish` (271-298) discards every call after a finish call in the same response; `prepare/aprepare` (375-470) **partitions blocked actions** (`state.pop_blocked_action`) before running the rest; `_one_edit_per_message` (337-374) replaces a second edit of one message with an error observation quoting the first edit, because both calls read pre-batch state; `_ends_turn` (299-336) keeps only the first successful turn-ending call.
- `agent.py:1097-1310` — `_astep`: pending actions re-execute as implicit confirmation; a condenser runs before each LLM call; four LLM failure classes get **different recoveries** (malformed call → error message, continue; content filter → nudge; malformed history / context overflow → condensation).
- `agent.py:1560-1711` — parse → alias-normalize → `fix_malformed_tool_arguments` → Pydantic validate → on failure `_emit_tool_error` emits a **paired ActionEvent + AgentErrorEvent** so the model sees a call id. Errors name parameters only, never values. `agent/utils.py:125-250` decodes JSON-string arrays/objects, rejoins chunked strings, truncates trailing garbage, strips XML fragments from tool names.
- `agent/parallel_executor.py:1-323` — thread pool; lock keys from `declared_resources()` (`declared=False` → serialize on `tool:<name>`); ValueError → agent-fixable error, other exceptions → internal; cancel checked before the lock and before the run; an interrupted batch returns completed results plus synthetic cancel observations.
- `conversation/stuck_detector.py:27-110, 181-260` (+ `conversation/types.py:231-252`) — action/observation repeat 4, action/error repeat 3, monologue, alternating A-B; 20-event window; **one nudge before declaring STUCK**.
- `tool/tool.py:215-249, 347-425` — MCP annotations as contract (`readOnlyHint` false, `destructiveHint` **true**, `idempotentHint` false`); `ToolDefinition` carries `action_type`, `observation_type`, `ends_turn`, `response_schema`. `tool/schema.py:207-224, 355-424` — `extra="forbid", frozen=True`; `Observation` = `content[] + is_error + follow_up_events()`.
- `event/security.py:1-48`, `security/confirmation_policy.py:43-56` — batch-level `SecurityAnalysisEvent` visible even under `NeverConfirm`; `ConfirmRisky(HIGH, confirm_unknown=True)`. `critic_mixin.py:20-100` — score on finish; `IterativeRefinementConfig(0.6, 3)` injects a follow-up message. `utils/truncate.py:12` caps tool text at 50 000 chars.
- `conversation/impl/local_conversation.py:2908-3060` — run loop: stuck → pause/confirm → step → cost budget (930-945) → `max_iteration_per_run` (500) → ERROR. `event_store.py:45-64` — append-only, fsync'd log; resume = replay.

### open-interpreter (Codex fork) — `60fe0c1209337e5b38000907ee2ea8139923c303`, Apache-2.0

- `codex-rs/core/src/tasks/regular.rs:100-182` — turns loop while input is pending; terminal error, exhausted work budget or interrupt **preserves** queued input instead of reopening the turn.
- `codex-rs/core/src/tools/parallel.rs:191-560` — per-call `supports_parallel` from the router; abort-before-dispatch yields a synthetic "aborted before dispatch" output.
- `codex-rs/core/src/tools/context.rs:470-660` — truncation as **budget arithmetic**: header (`Chunk ID`, `Wall time`, exit code, `Original token count`) plus a policy shrunk until header+body fits, so the model never sees a truncated header.

### UI-TARS-desktop — `3ac2cb8d946d78d5ff92ad17b318eaafa18c178c`, Apache-2.0

- `multimodal/gui-agent/shared/src/utils/actions.ts:20-140` — explicit **verb alias table** (`left_single`/`leftclick`/`select` → canonical) and a serializer emitting `'unsupported'` for unknown params. `GUIAgent.ts:115-430` — loop cap, `asyncRetry` around execution, abort handling.

### Agent-S — `0e6270afcc0d74dff3701818a8a28e099b573d26`, Apache-2.0

- `gui_agents/s2/agents/worker.py:155-246` — a separate **reflection agent** critiques the last action; its text is injected into the next prompt.

OpenHands UI repo (`8dbabd14…`, MIT) is Electron/React only — **ignore**. **Not inspected (unknown):** `browser-use`, `cua`, `pipecat`, `AXSwift`, `UFO`, `gemini-live-api-examples`; Gemini Live's tolerance for extra declaration keys is unverified.

## 2. Matrix

| Repo | Rev | License | Capability | Advantage over Thozha | Integ. | Verdict |
|---|---|---|---|---|---|---|
| software-agent-sdk | 07323dd | MIT | batch lifecycle, arg repair, error-as-observation, annotations, partition, condenser, critic | no per-turn batch, annotations or partition | Med | **Adapt** |
| open-interpreter | 60fe0c1 | Apache-2.0 | budgeted truncation + header, per-tool parallel flag, abort semantics | truncation is silent and count-only | Low–Med | **Adapt** |
| UI-TARS-desktop | 3ac2cb8 | Apache-2.0 | verb aliasing, multi-action turn, retry wrapper | no verb aliasing on the Live path | Low | **Port (alias table)** |
| Agent-S | 0e6270a | Apache-2.0 | reflection critic fed forward | recovery re-plans but never critiques | Low | **Adapt (idea)** |
| OpenHands UI | 8dbabd1 | MIT | — | — | — | **Ignore** |

Security note: SDK defaults (`destructiveHint=true`, unknown-risk confirm) are worth copying; Thozha's own `AuthorizationPolicy` is already stricter.

## 3. Thozha today (verified)

`Objective.swift:305-750` is a bounded ReAct loop: `maxPlannerCalls=6` (262), `maxSteps=16` (263), cooperative cancel at 415/493/590/673. A planner turn returns a **batch of steps**; each binding step is revalidated against a fresh observation (547), but execution is sequential and the batch aborts on the first unverified interaction (680). Repair exists: `PlanStep` coerces numbers/bools to strings (123-135), `PlanValidator` rejects unknown verbs/missing fields (178-206), feedback is replayed twice (428-486). `consecutiveFailures >= 3` (686) covers only target/menu-missing and dispatch failure; duplicate side effects are suppressed via `executedCounts` (556-572).

Untracked and already in the tree: `ThozhaCore/AgentTools.swift` (307 lines) and `FileTools.swift` (264) — a sibling change, not mine. They already provide `AgentToolStatus`/`AgentToolResult` (9-65), tolerant `AgentToolArguments` (86-137), `AgentToolCallGuard` with FNV-1a fingerprints and a no-progress digest (142-217), `AgentToolSchemas` (221-273), `ToolInvocation` (277-284) and `AgentObservationBudget` (289-307). Recommendations below are therefore **shallow extensions of that work, not new designs**.

Live-path gaps: `LiveSession.parse` (334-368) emits one `.toolCall` per `functionCall`; `respondTool` (258-261) sends one response per call; `onLive` (AppModel 1787-1902) gives each call its own Task with no per-turn cap, timeout, batch or blocked-action notion, and results are ad-hoc dicts (1841/1851/1887). `dispatch` re-parses with `LocalIntent.parse` (934) after routing; `onLive` decodes args twice (1879-1883). `ObjectiveEngine` has no cost or wall-clock budget. `TaskRecord` persists state and a checkpoint (`Tasks.swift:5-30`) but not the step trace.

**Thozha is ahead on:** `AuthorizationPolicy` with dialog causality (`Objective.swift:846-898`) versus SDK `ConfirmRisky`, and proof-based completion with stale-content rejection (323-335, 529-537) versus trusting a finish tool.

## 4. Prioritized, testable recommendations

1. **Per-turn tool batch with partitioning.** Buffer `.toolCall` events for one turn (flush on `turnComplete`/`IDLE` or 150 ms), classify via a local annotation table, run read-only calls concurrently and state-changing calls in input order, then emit **one** `toolResponse`. *Test:* 3 calls → one frame, order preserved; `toolCallCancellation` drops unstarted calls and returns `cancelled`.
2. **`ToolAnnotations` table** (`readOnly/destructive/idempotent/endsTurn`, defaults destructive=true, readOnly=false) beside `AgentToolSchemas`, kept local until Gemini's key tolerance is verified. *Test:* covers every declaration and is the only input to (1).
3. **Collapse `ToolInvocation([String:String])` into the envelope.** It duplicates `AgentToolArguments` and cannot carry numbers, booleans or nested values. *Test:* `amount: 3` / `show_only: true` round-trip without lossy coercion.
4. **Report truncation.** `AgentObservationBudget.elements` caps at 80 with no signal. Add `omitted` counts to `AgentToolResult.data` and state them in the planner context. *Test:* a 300-element observation reports the omitted count and the prompt contains it.
5. **Wire `AgentToolCallGuard` into both paths.** It exists but `ObjectiveEngine` still uses `consecutiveFailures >= 3`. Call `check` before dispatch, `record` after, with the fresh observation digest. *Test:* the same failing `click` thrice → third returns `repeatedFailure` and is not dispatched; a changing observation does not trip it.
6. **Budget the objective, not just the planner.** Add `deadline` and `maxPlannerTokens` beside `maxPlannerCalls`/`maxSteps`, each with a distinct `ObjectiveResult` reason. *Test:* forced deadline returns `.budget` with its own reason and no further planner call.
7. **Bound every Live tool call.** Wrap each `onLive` branch in a timeout returning `AgentToolResult(status: .failed, …)` and apply the guard there too. *Test:* a stalled executor yields a timeout, and every call id receives exactly one response.
8. **Delete the double parse.** `dispatch` should consume the upstream structured intent (remove AppModel 934; 1879-1883 decodes once into the same envelope). *Test:* a parse counter shows one parse per utterance for text and voice.
9. **Persist the step trace.** Append `TraceEntry`s to `TaskRecord` via `ObjectiveEngine.onStep` and rebuild `executedCounts` on resume. *Test:* persist after step 3, reload, assert step 3's duplicate is still refused.
10. **One response encoder.** Route `respondTool` through `AgentToolResult.payload` so no branch can emit an untyped `{"error": …}`. *Test:* every branch payload validates against one schema and contains no `error` key.

**Unknowns:** none of the four projects was executed; Codex's streaming argument accumulation was not read; `AgentTools.swift`/`FileTools.swift` are uncommitted and their call-site wiring was not reviewed.
