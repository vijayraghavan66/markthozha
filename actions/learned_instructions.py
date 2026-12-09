"""Explicit conversational teaching for owner-reviewed guidance."""
from __future__ import annotations

from core.workflows import WorkflowError, WorkflowStore


def _store() -> WorkflowStore:
    from core.paths import memory_dir
    return WorkflowStore(memory_dir() / "workflows.json")


def learned_instructions(parameters: dict, player=None) -> str:
    p = dict(parameters or {})
    operation = str(p.get("operation") or "learn").strip().lower()
    if operation != "learn":
        return "Choose learn to save an explicitly taught instruction as a disabled draft."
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
    "brief": "Save an explicitly taught user preference or guideline as a disabled, reviewable draft.",
    "description": (
        "Use only when the user explicitly asks Thozha to remember, learn, or apply an instruction "
        "in future conversations (for example, 'Whenever you research a repository, inspect source files'). "
        "Do not save ordinary conversation, inferred preferences, secrets, credentials, or literal private "
        "paths. This creates an instructional draft only; it does not activate the instruction. The owner "
        "must review it in Learning Center. Kind is personal_preference, behavioral_guideline, or "
        "project_instruction."
    ),
    "parameters": {
        "type": "OBJECT",
        "properties": {
            "operation": {"type": "STRING", "enum": ["learn"]},
            "title": {"type": "STRING", "description": "Short owner-visible title"},
            "kind": {"type": "STRING", "enum": [
                "personal_preference", "behavioral_guideline", "project_instruction"]},
            "instruction": {"type": "STRING", "description": "The concise instruction to review"},
        },
        "required": ["operation", "title", "kind", "instruction"],
    },
    "handler": learned_instructions,
}
