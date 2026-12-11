"""Explicit conversational teaching for owner-reviewed guidance."""
from __future__ import annotations

from core.workflows import WorkflowError, WorkflowStore


def _store() -> WorkflowStore:
    from core.paths import memory_dir
    return WorkflowStore(memory_dir() / "workflows.json")


def _status(query: str = "") -> str:
    """Read the store itself so approval is confirmed from disk, not from the user's report."""
    store = _store()
    active = {r["name"] for r in store.reviewed_instructions(max_items=20, max_chars=6000)}
    q = " ".join(query.lower().split())
    rows = [r for r in store.list() if r.get("skill_type") == "instructional"
            and r.get("state") != "deleted"
            and (not q or q in str(r.get("name", "")).lower()
                 or q in str(r.get("instructions", "")).lower())]
    if not rows:
        return "No learned instructions match that." if q else "No learned instructions are saved."
    lines = []
    for r in rows:
        if r["name"] in active:
            state = "APPROVED and active"
        elif r.get("state") == "reviewed":
            state = "approved but changed since review; re-approve in Learning Center"
        else:
            state = f"NOT approved (state: {r.get('state')})"
        lines.append(f"- {r['id']} '{r['name']}': {state}. Instruction: {r.get('instructions', '')}")
    return "Learned instructions read from the store:\n" + "\n".join(lines)


def learned_instructions(parameters: dict, player=None) -> str:
    p = dict(parameters or {})
    operation = str(p.get("operation") or "learn").strip().lower()
    if operation in {"list", "status", "check"}:
        return _status(str(p.get("title") or ""))
    if operation != "learn":
        return "Choose learn to save an instruction, or list/status to check what is approved."
    title = " ".join(str(p.get("title") or "").split())
    instruction = " ".join(str(p.get("instruction") or "").split())
    kind = str(p.get("kind") or "").strip().lower()
    if not title or not instruction:
        return "Provide a short title and the exact instruction you want Thozha to learn."
    try:
        row = _store().create_skill_draft(
            name=title, trigger=f"Instruction: {title[:107]}", skill_type="instructional",
            steps=[], provenance={"origin": "conversation", "source": "owner_instruction"},
            instructions=instruction, instruction_kind=kind)
        if callable(getattr(player, "show_learning_center", None)):
            player.show_learning_center()
        return (f"Saved {row['id']} as a disabled learning draft. Review and approve it in "
                "Learning Center before it can guide future conversations.")
    except WorkflowError as exc:
        return f"Learning request refused: {exc}"
    except Exception as exc:
        return f"Learning request failed ({type(exc).__name__})."


TOOL = {
    "name": "learned_instructions",
    "tier": "core",
    "brief": "Save a taught preference as a reviewable draft, or verify which learned instructions are approved.",
    "description": (
        "Use only when the user explicitly asks Thozha to remember, learn, or apply an instruction "
        "in future conversations (for example, 'Whenever you research a repository, inspect source files'). "
        "Do not save ordinary conversation, inferred preferences, secrets, credentials, or literal private "
        "paths. This creates an instructional draft only; it does not activate the instruction. The owner "
        "must review it in Learning Center. Kind is personal_preference, behavioral_guideline, or "
        "project_instruction. Use operation=status (optional title to filter) to verify from the store "
        "whether an instruction is actually approved and active; never rely on the user's report. "
        "Approved instructions take effect immediately via this check, even mid-session."
    ),
    "parameters": {
        "type": "OBJECT",
        "properties": {
            "operation": {"type": "STRING", "enum": ["learn", "list", "status"]},
            "title": {"type": "STRING", "description": "Short owner-visible title"},
            "kind": {"type": "STRING", "enum": [
                "personal_preference", "behavioral_guideline", "project_instruction"]},
            "instruction": {"type": "STRING", "description": "The concise instruction to review"},
        },
        "required": ["operation"],
    },
    "handler": learned_instructions,
}
