"""desktop_agent — general, Accessibility-first computer interaction tool.

One typed capability replaces per-example handlers (brightness, Calculator
lookups, ...). Gemini passes the user's objective plus a coarse intent; host
code resolves and opens the app, observes its scoped Accessibility tree,
matches the described control generically, asks a text-only planner for
navigation when needed, validates every step, and executes through the
existing native dispatcher under the single desktop owner lease.
"""
from __future__ import annotations

import time

from core import outcome


def _pointer(player):
    cb = getattr(player, "show_pointer_event", None) if player is not None else None
    return cb if callable(cb) else (lambda _e: None)


def _resolve_pid(app: str, player) -> tuple[int, str]:
    from actions.computer_control import _wait_for_explicit_target_foreground
    dispatch = getattr(player, "run_tool", None) if player is not None else None
    if not callable(dispatch):
        return 0, outcome.failed("desktop_agent", "the application dispatcher is unavailable", app=app)
    opened = dispatch("open_app", {"app_name": app})
    if outcome.is_problem(opened):
        return 0, opened
    pid = _wait_for_explicit_target_foreground(app, timeout=3.0) or _wait_with_partial_tree(app)
    if not pid:
        return 0, outcome.failed("desktop_agent",
                                 f"{app} opened but did not expose an Accessibility window", app=app)
    return pid, ""


def _wait_with_partial_tree(app: str, timeout: float = 6.0) -> int:
    """Large windows (process tables, long lists) exceed the short probe budget.
    Accept the exact named process once it exposes any AX elements."""
    from core import appidentity, screenview
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for match in appidentity.running(app, include_self=False):
            pid = int(getattr(match, "pid", 0) or 0)
            if pid and screenview.look_application(pid, app, budget_s=1.5).elements:
                return pid
        time.sleep(0.2)
    return 0


def _frontmost_target() -> tuple[int, str]:
    from core import screenview
    try:
        pid = int(screenview.foreground_pid() or 0)
        if pid and not screenview.is_own_pid(pid):
            from AppKit import NSRunningApplication
            running = NSRunningApplication.runningApplicationWithProcessIdentifier_(pid)
            return pid, str(running.localizedName() or "") if running else ""
    except Exception:
        pass
    return 0, ""


def desktop_agent(parameters: dict, player=None) -> str:
    p = dict(parameters or {})
    goal = " ".join(str(p.get("goal") or "").split())[:1000]
    intent = str(p.get("intent") or "do").strip().lower()
    target = " ".join(str(p.get("target") or "").split())[:120]
    app = " ".join(str(p.get("app") or "").split())[:80]
    text = str(p.get("text") or "")[:4000]
    if not goal:
        goal = f"{intent} {target} in {app}".strip()
    # Contextual follow-ups ("go back", "the other one", "continue"): reuse the
    # last objective's app, revalidated below by resolving it again (never a
    # stale pid, rect or coordinate). The previous objective is passed to the
    # planner as context, not replayed.
    with _CTX_LOCK:
        last = dict(_LAST)
    if not app and last.get("app") and _is_followup(goal):
        app = last["app"]
    if last.get("goal") and _is_followup(goal):
        goal = f"{goal}\n(Follow-up. Previous objective: {last['goal'][:300]}; " \
               f"last result: {last.get('result', '')[:200]})"
    from core import diagnostics
    trace = diagnostics.start("desktop", "desktop_agent", intent=intent, app=app,
                              target=target[:60])
    result = _desktop_agent(goal, intent, target, app, text, player)
    diagnostics.finish(trace, result)
    with _CTX_LOCK:
        _LAST.update(app=app or _LAST.get("app", ""), goal=goal.split("\n(Follow-up")[0],
                     target=target, result=str(result)[:300], at=time.time())
    return result


import threading as _threading
import re as _re
_CTX_LOCK = _threading.Lock()
_LAST: dict = {}
_FOLLOWUP = _re.compile(
    r"\b(that|this|it|the other|second|third|next|previous|again|back|continue|same|"
    r"instead|different approach|what happened|there)\b", _re.I)


def _is_followup(goal: str) -> bool:
    return bool(_FOLLOWUP.search(goal or "")) and len((goal or "").split()) <= 14


def _desktop_agent(goal, intent, target, app, text, player) -> str:
    from core import screenview
    if screenview._OS != "mac":
        return outcome.failed("desktop_agent", "Accessibility-first desktop control is implemented for macOS")

    # Files/folders: resolve by path and open like a double-click. Far more
    # reliable than hunting desktop icons in the Accessibility tree.
    if intent in {"open", "click", "do"} and target and app.lower() in {"", "finder", "desktop"}:
        from core import file_open
        hits = file_open.resolve(target)
        if len(hits) == 1 and hits[0].suffix != ".app":
            ok, detail, path = file_open.open_named(target)
            if ok:
                return outcome.done("desktop_agent", intent="open", app="Finder",
                                    activated=str(path), detail=detail, verified=True)
        elif len(hits) > 1:
            return outcome.ask("desktop_agent", "Several items match: "
                               + ", ".join(str(h) for h in hits[:5]) + ". Which one?")

    if app:
        pid, problem = _resolve_pid(app, player)
        if problem:
            return problem
    else:
        pid, app = _frontmost_target()
        if not pid:
            return outcome.ask("desktop_agent", "Which application should I look at?")

    from core import desktop_agent as agent, screenact
    from core.native_desktop import owner_lease
    from actions.computer_control import _user_interrupt_event
    pointer = _pointer(player)
    log = getattr(player, "write_log", None) if player is not None else None

    try:
        with _user_interrupt_event(player) as cancelled:
            # Pointer-free AX actions only: mouse motion must not cancel them.
            with owner_lease(cancel_event=cancelled, timeout=agent.MAX_SECONDS,
                             include_motion=False) as check:
                def guarded():
                    if cancelled.is_set():
                        raise agent.Cancelled("cancelled by the user")
                    check()

                planner = None
                try:
                    planner = agent.codex_text_planner(cancel_event=cancelled, owner_check=check)
                except Exception:
                    planner = None  # local resolution still works without a planner
                if planner is not None and callable(log):
                    log("SYS: Semantic planner receives a redacted Accessibility summary "
                        "(control labels/roles only, no screenshot, no field contents).")
                ctx = agent.Context(
                    observe=lambda: screenview.look_application(pid, app, budget_s=1.5, allow_ocr=False),
                    activate=lambda el: screenact.accessibility_click(
                        el, pid=pid, observer=pointer, allow_background=True),
                    type_text=lambda value, el: screenact.accessibility_type_text(
                        value, pid=pid, observer=pointer),
                    guide=pointer, check=guarded, plan=planner, pause=time.sleep,
                )
                result = agent.run(goal, intent=intent, target=target, app=app, ctx=ctx, text=text)
                if intent in {"open", "click"} and target and outcome.is_problem(result):
                    # Items outside the window-scoped scan (Finder desktop icons
                    # expose only AXOpen on an AXImage) — open by exact label.
                    ok, detail, rect = screenview.open_mac_item_by_label(pid, target)
                    if ok:
                        if rect:
                            x, y = rect[0] + rect[2] // 2, rect[1] + rect[3] // 2
                            pointer({"phase": "dispatched", "action": "click", "x": x, "y": y,
                                     "target": target, "origin": "element"})
                        return outcome.done("desktop_agent", intent=intent, app=app,
                                            activated=target, detail=detail, verified=True)
                return result
    except agent.Cancelled:
        pointer({"phase": "clear"})
        return outcome.failed("desktop_agent", "cancelled by the user; nothing further was done", app=app)
    except Exception as exc:
        pointer({"phase": "clear"})
        return outcome.failed("desktop_agent", f"stopped ({type(exc).__name__}: {str(exc)[:160]})", app=app)


TOOL = {
    "name": "desktop_agent",
    "tier": "core",
    "description": (
        "General computer interaction for ANY application, without screenshots. Works inside browsers too (Dia, Chrome, Arc tabs, pinned chats, links) - use it to click page/sidebar items when JavaScript-from-Apple-Events is off. To open a file or folder by name (Desktop/Documents/Downloads/home), call with intent=open and target=<name>; it opens it directly by path - never use screenshots/coordinates for that. Use it whenever "
        "the user wants to find, be shown/pointed to, highlight, have explained, open, click, or "
        "operate something inside an app or window - e.g. 'show me where to change the refresh "
        "rate', 'point me to Bluetooth in Settings', 'what's in this window', 'open the Format "
        "menu in TextEdit'. No fixed list of apps or controls: it inspects the app's live "
        "Accessibility tree, navigates (with a text-only planner) and verifies the result. "
        "intent: find|point|highlight|explain = navigate there and show the control with the "
        "ghost cursor WITHOUT clicking or changing it; teach = step-by-step lesson: Thozha highlights each control and waits for the USER to click it, advancing only when the window actually changes (use for 'teach me / walk me through / show me how'); open|click = activate a non-consequential "
        "control; type = enter text in an editable field; do = a multi-step task. "
        "Put the application in 'app' as the user named it (e.g. 'System Settings'); omit it for "
        "the current window. Put the control/section the user described in 'target' in their "
        "words. Report the returned status honestly: pointed=True clicked=False means you only "
        "showed it; 'failed' with visual_fallback means Accessibility was insufficient and a "
        "screenshot (computer_control action=computer_use, needs consent) would be required - "
        "offer it, don't do it silently. For a Calculator product keep computer_control."
    ),
    "brief": ("Find/point/highlight/explain/open/click/type in any app via Accessibility; "
              "no screenshot. intent + app + target."),
    "parameters": {
        "type": "OBJECT",
        "properties": {
            "goal": {"type": "STRING", "description": "The user's full request in plain English."},
            "intent": {"type": "STRING",
                       "enum": ["find", "point", "highlight", "explain", "teach", "open", "click", "type", "do"],
                       "description": "What the user wants done with the target."},
            "app": {"type": "STRING", "description": "Application as the user named it; empty = current window."},
            "target": {"type": "STRING", "description": "The control, section or setting described, in the user's words."},
            "text": {"type": "STRING", "description": "For intent=type: the text to enter."},
        },
        "required": ["goal", "intent"],
    },
    "handler": desktop_agent,
}
