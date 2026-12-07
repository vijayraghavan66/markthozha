# Durable specialist tasks

## How delegation works

Top-level `general` and `researcher` task profiles can assign up to three
focused child tasks to the shipped `researcher`, `coder`, or `verifier` roles.
Each child is a separate record in Mark's durable task store. Its real tool,
progress, state, error, result, and output files remain attached to that child.
The parent enters `waiting_children`, releases its worker slot, and resumes only
after every child is done, failed, or cancelled. The parent's checkpoint keeps
the delegation tool result; a stable tool-call key prevents a restart from
creating the same child twice. Child tasks cannot delegate, so the graph has one
bounded level and cannot recurse.

The existing worker pool remains the concurrency limit (1–4 workers, configured
by `tasks_max_parallel`). Child inputs must be regular files inside the parent's
workspace, at most three files per assignment. Inputs are copied into the
child's private workspace. Completed outputs from its `files/` directory are
copied back under `delegates/<child-id>/` with a 2 MB per-file and 10 MB total
limit; symlinks are skipped. A parent can query only its own child IDs.

Cancellation propagates from a parent to active children. “Finish and write up”
asks active children to finish their current work and then resumes the parent
for its final report. Startup recovery requeues interrupted children and
reconciles parents waiting for children.

## Shipped roles and their actual capabilities

- **Researcher:** staged source research. It can search and read public pages,
  record claims with exact quotes, and verify those quotes against fetched page
  text. Web content is treated as untrusted input.
- **Coder:** writes actual source/project files inside its isolated task
  workspace. It cannot execute code, install packages, or access the user's
  project workspace. Use the separately constrained Codex workspace builder
  when a real build is needed.
- **Verifier:** independently reviews copied files and reports evidence-backed
  findings. It cannot execute tests or builds. A local trusted verification
  step is required for runtime claims.

The parent receives child status and result text from the durable store and may
copy a child's output files into its own workspace before assigning them to a
verifier. A distinct verifier task is a separate model run with its own input
copies; the product does not claim independence if that task was not actually
started and completed.

## Verification boundary

`tools/test_task_delegation.py` uses a deterministic fake model and temporary
task stores. It checks role allowlisting, no recursive delegation, durable
child records, idempotent creation after retry, parent wait/resume, child
artifact transfer, parent-scoped status, and checkpointed worker yield. These
tests do not call a live provider and do not prove that a model will choose to
delegate on a particular request. No local project test/build is run by the
background `coder` or `verifier` role.
