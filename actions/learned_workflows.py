"""Owner-reviewed deterministic desktop workflows."""
from __future__ import annotations

from core.workflows import WorkflowError, WorkflowStore


def _store() -> WorkflowStore:
    from core.paths import memory_dir
    return WorkflowStore(memory_dir() / "workflows.json")


def _describe(row: dict) -> str:
    steps = "; ".join(
        f"{step['tool']} {step['parameters']}" for step in row.get("actions", [])
    )
    return (f"{row['id']} · {row['state']} · {row['name']} · say exactly: "
            f"{row['trigger']} · v{row['version']} · {steps}")


def learned_workflows(parameters: dict, player=None) -> str:
    p = dict(parameters or {})
    store = _store()
    operation = str(p.get("operation") or "list").strip().lower()
    try:
        if operation == "list":
            rows = store.list()
            return "\n".join(_describe(row) for row in rows) if rows else "No reusable workflows yet."
        if operation == "create":
            row = store.create_draft(p.get("name", ""), p.get("trigger", ""), p.get("actions"))
            return (f"Created workflow draft {row['id']}. It is disabled until you review and "
                    "approve the exact steps in the Workflows panel.")
        workflow_id = str(p.get("id") or "").strip()
        if not workflow_id:
            return "Name the workflow id shown by the list operation."
        if operation == "update":
            row = store.update_draft(workflow_id, name=p.get("name"), trigger=p.get("trigger"),
                                     steps=p.get("actions"))
            return (f"Updated {row['id']} to version {row['version']} as a disabled draft. "
                    "Review it again in the Workflows panel before running it.")
        if operation == "disable":
            row = store.review(workflow_id, False)
            return f"Disabled workflow {row['id']}."
        if operation == "run":
            row = store.get(workflow_id)
            if row is None:
                return "No workflow has that id."
            phrase = str(p.get("phrase") or "")
            from core.workflows.store import normalize_trigger
            if normalize_trigger(phrase) != row.get("normalized_trigger"):
                return "The phrase must exactly match that workflow's reviewed trigger."
            dispatch = getattr(player, "run_tool", None)
            if not callable(dispatch):
                return "The desktop action dispatcher is not available in this session."
            result = store.run(workflow_id, dispatch)
            results = list(result.get("results") or [])
            verified_steps = sum(item.get("status") == "done" for item in results)
            attempted_steps = len(results)
            count = len(row.get("actions", []))
            if result["verified"]:
                return (f"Workflow {row['name']} completed and each step reported verified: "
                        f"{verified_steps}/{count}.")
            if result["dispatched"]:
                return (f"Workflow {row['name']} dispatched {attempted_steps}/{count} steps, but the results "
                        "are unverified. Check the activity log before relying on the outcome.")
            return (f"Workflow {row['name']} stopped after a failed step: "
                    f"{verified_steps}/{count} steps reported verified before failure. "
                    "Check the activity log.")
        return "Choose list, create, update, disable, or run. Approval and deletion are available in the Workflows panel."
    except WorkflowError as exc:
        return f"Workflow request refused: {exc}"
    except Exception as exc:
        return f"Workflow request failed ({type(exc).__name__})."


TOOL = {
    "name": "learned_workflows",
    "tier": "core",
    "brief": ("Create, list, revise, disable, or run owner-reviewed typed desktop workflows. "
              "New or changed workflows stay disabled until the owner approves exact steps "
              "in Setup → Reviewed Workflows."),
    "description": (
        "Manage reviewed reusable desktop workflows. create makes a disabled draft; "
        "the owner must inspect and approve the exact steps in the Workflows panel. "
        "Only open_app and low-risk window_control actions are accepted; shell, typing, "
        "messages, file writes, purchases, and destructive operations are never stored. "
        "update creates a new disabled version. run executes only an enabled workflow "
        "when phrase exactly matches its reviewed trigger. list shows IDs and review state."),
    "parameters": {
        "type": "OBJECT",
        "properties": {
            "operation": {"type": "STRING", "enum": ["list", "create", "update", "disable", "run"]},
            "id": {"type": "STRING", "description": "Workflow id returned by list/create"},
            "name": {"type": "STRING", "description": "Owner-visible workflow name"},
            "trigger": {"type": "STRING", "description": "Exact phrase that will trigger the workflow"},
            "phrase": {"type": "STRING", "description": "For run: exact phrase the owner asked to execute"},
            "actions": {"type": "ARRAY", "items": {"type": "OBJECT",
                "properties": {
                    "tool": {"type": "STRING", "enum": ["open_app", "window_control"]},
                    "parameters": {"type": "OBJECT", "properties": {
                        "app_name": {"type": "STRING"},
                        "action": {"type": "STRING"},
                        "app": {"type": "STRING"},
                        "monitor": {"type": "STRING"},
                    }},
                }, "required": ["tool", "parameters"]}},
        },
        "required": ["operation"],
    },
    "handler": learned_workflows,
}
