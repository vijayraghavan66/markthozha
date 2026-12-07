# Owner-reviewed workflows

Reusable workflows are stored as typed data in `memory/workflows.json`; they
are not saved prompts or shell scripts. Each has a visible name, exact trigger
phrase, platform, required capability list, version history, run count, and last
result.

## Lifecycle

1. Ask JARVIS to save an exact phrase and a short action sequence.
2. The `learned_workflows` action creates a disabled draft.
3. Open Setup → Reviewed Workflows and inspect the exact steps.
4. Approve the draft in the UI. Any later edit creates a new disabled version.
5. An exact trigger phrase runs deterministically before the local text model is
   called. The action result is spoken, and the UI records whether steps were
   verified, merely dispatched, or stopped after a failure.

Only `open_app` and selected low-risk `window_control` actions are accepted.
Shell, file writes, typing, messages, purchases, and destructive actions are
not supported. A workflow cannot run until it is enabled in the native panel.
Stored steps are revalidated both when approved and at runtime; the in-process
run lock is shared across all workflow-store instances.

## Limits and checks

The action list is capped at 12 steps and the store at 100 workflows. Exact
trigger collisions are refused. Runs stop at the first failed or confirmation
result. `started` and `unverified` tool responses are never reported as
verified completion. Current OS capability failures are reported by the native
action rather than bypassed by the workflow.

`tools/test_workflows.py` covers typed-action validation, draft approval,
version re-review, storage tampering, concurrent duplicate runs, and result
truthfulness. `tools/test_workflow_pipeline_fast_path.py` verifies an exact
trigger runs without a language-model request. Native approval and real desktop
execution still require an unlocked Mac.
