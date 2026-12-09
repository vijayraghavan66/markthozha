"""Open and control the owner-visible Teach Mode session."""
from __future__ import annotations

from core.teach_mode import get_teach_session


def teach_mode(parameters: dict, player=None) -> str:
    operation = str((parameters or {}).get("operation") or "open").strip().lower()
    session = get_teach_session()
    if operation == "open":
        open_panel = getattr(player, "show_learning_center", None)
        if callable(open_panel):
            open_panel()
            return ("Learning Center opened. Observation is off until you choose specific apps, "
                    "confirm the visible scope, and press Start Observing.")
        return "Learning Center is unavailable in this interface; no observation started."
    if operation == "status":
        status = session.status()
        return (f"Teach Mode {status['state']}; {status['event_count']} local semantic events; "
                f"{status['remaining_seconds']} seconds remain.")
    if operation == "stop":
        events = session.stop("Stopped at the owner's request.")
        return f"Teach Mode stopped. {len(events)} in-memory events are ready for review; nothing was saved yet."
    return "Choose open, status, or stop. Starting observation requires the owner to click in Learning Center."


TOOL = {
    "name": "teach_mode",
    "tier": "core",
    "brief": "Open the Learning Center or report and stop the active, explicitly authorized Teach Mode session.",
    "description": (
        "Use open when the user explicitly asks to teach, demonstrate, or watch and learn. "
        "Opening the panel does not start observation. Only the owner can select applications, "
        "review the scope, and press Start Observing. status reports the current scoped session. "
        "stop ends an active session. Teach Mode is local, time-limited, and never sends screenshots."
    ),
    "parameters": {
        "type": "OBJECT",
        "properties": {"operation": {"type": "STRING", "enum": ["open", "status", "stop"]}},
        "required": ["operation"],
    },
    "handler": teach_mode,
}
