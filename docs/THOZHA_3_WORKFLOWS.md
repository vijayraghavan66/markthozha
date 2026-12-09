# Owner-reviewed workflows and skill records

Reusable workflows and skill proposals share typed records in
`memory/workflows.json`; they are not shell scripts. Records classify a skill
as instructional, deterministic local, multi-step workflow, research,
development, native desktop, or agent based. They include a visible name,
trigger, platform, derived capability list, provenance, version history, and
last result.

## Lifecycle

1. Ask Thozha to save an exact phrase and a short action sequence.
2. The `learned_workflows` action creates a disabled draft. Teach Mode can call
   `WorkflowStore.create_skill_draft(...)` with the `native_desktop` kind and
   `user_demonstration` provenance after turning observations into typed steps.
3. Open Setup → Learning Center and inspect the exact steps and provenance.
4. Approve the draft in the UI. The approval digest binds its identity, trigger,
   kind, instructions, typed steps, platform, derived capabilities, provenance,
   and version. Any later edit creates a new disabled version.
5. An exact trigger phrase runs deterministically before the local text model is
   called. The action result is spoken, and the UI records whether steps were
   verified, merely dispatched, or stopped after a failure.

Only `open_app` and selected low-risk `window_control` actions are accepted by
the current executable adapter. Capability requirements are derived from those
typed steps; caller-supplied unknown or mismatched capabilities are rejected.
The registry currently grants only `application_launch` to `open_app` and
`window_management` to the selected `window_control` operations.
Shell, file writes, typing, messages, purchases, and destructive actions are
not supported. Instructional, research, development, and agent-based records
can be stored as bounded proposals with no executable steps; review does not
enable them. A workflow cannot run until it is enabled in the native panel.
Stored steps and the complete approved manifest are revalidated before runtime;
the in-process run lock is shared across all workflow-store instances.

## Limits and checks

The action list is capped at 12 steps and the store at 100 workflows. Exact
trigger collisions are refused. Runs stop at the first failed or confirmation
result. `started` and `unverified` tool responses are never reported as
verified completion. Bounded local run history records the skill version,
duration, typed step names, status categories, and a short failure category; it
does not retain tool results or arguments. The Learning Center can surface a
review suggestion after a failed or unverified step, but never edits a skill
automatically. Restoring a version creates a new disabled revision that must
be reviewed again. Current OS capability failures are reported by the native
action rather than bypassed by the workflow.

## Imported instructional skills

The first importer supports only a local, owner-selected `SKILL.md` using a
restricted `name`/`description` YAML frontmatter subset. Thozha reads at most
64 KiB, does not fetch source URLs or execute scripts, and requires a pinned
HTTPS source URL, hexadecimal revision, and license identifier. Unsupported
frontmatter, code blocks, active HTML, credential/path content, or requests for
unauthorized capabilities are refused. The imported item is a disabled,
non-executable artifact and stays out of model prompts. After inspecting its
source, revision, license, and content, the owner can create a separate local
guidance draft; that copy still needs its own review. This importer does not
support OpenJarvis TOML pipelines, network resolvers, arbitrary scripts, or
automatic dependency installation.

`tools/test_workflows.py` covers typed-action validation, draft approval,
approval-manifest binding and tamper detection, proposal-only skill types,
provenance, version re-review and restore, bounded execution learning,
legacy migration, concurrent duplicate runs, and result truthfulness.
`tools/test_workflow_pipeline_fast_path.py` verifies an exact trigger runs
without a language-model request. Native approval and real desktop execution
still require an unlocked Mac.
