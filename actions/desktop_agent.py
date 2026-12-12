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
    """Entry point. Multi-step objectives (intent=do) run in the background so
    the conversation continues; the verified result is announced through the
    player's speech channel and recorded on the owning task. Quick intents
    (find/point/open/click/type) stay synchronous."""
    p = dict(parameters or {})
    say = getattr(player, "request_say", None) if player is not None else None
    if (str(p.get("intent") or "do").strip().lower() == "do" and callable(say)
            and not p.pop("_sync", False)):
        if not _BG_LOCK.acquire(blocking=False):
            return outcome.ask("desktop_agent", "A computer objective is already running. "
                               "Wait for it, or cancel it, before starting another.")

        def work():
            try:
                result = _desktop_agent_sync(p, player)
                say("[COMPUTER OBJECTIVE FINISHED] Tell the user the outcome in one or two "
                    "sentences, honestly: only call it done if status=done. Result: "
                    + outcome.untrusted("desktop-agent-result", str(result)[:900]))
            except Exception as exc:
                say(f"[COMPUTER OBJECTIVE FAILED] It stopped ({type(exc).__name__}). Tell the user.")
            finally:
                _BG_LOCK.release()
        _threading.Thread(target=work, name="desktop-objective", daemon=True).start()
        return outcome.started("desktop_agent", objective=str(p.get("goal") or "")[:120],
                               note="runs in the background; the verified result follows")
    return _desktop_agent_sync(p, player)


def _desktop_agent_sync(p: dict, player=None) -> str:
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
    conv = _conversation_id()
    with _CTX_LOCK:
        last = dict(_LAST.get(conv) or {})
    if not app and last.get("app") and _is_followup(goal):
        app = last["app"]
    if last.get("goal") and _is_followup(goal):
        goal = f"{goal}\n(Follow-up. Previous objective: {last['goal'][:300]}; " \
               f"last result: {last.get('result', '')[:200]})"
        if _REPEAT.search(goal.split("\n")[0]):
            goal += ("\n(The user wants the previous objective performed exactly ONCE more "
                     "now. The window already showing its earlier result is not completion; "
                     "perform it one time, then answer done citing the new evidence. Do not "
                     "repeat it more than once.)")
    from core import diagnostics
    trace = diagnostics.start("desktop", "desktop_agent", intent=intent, app=app,
                              target=target[:60])
    tid = _track_start(goal, intent, app, conv)
    try:
        result = _desktop_agent(goal, intent, target, app, text, player)
    except BaseException as exc:
        _track_finish(tid, outcome.failed("desktop_agent", type(exc).__name__))
        raise
    if (_REPEAT.search(goal.split("\n(Follow-up")[0]) and "already_satisfied=true" in str(result)):
        # "Do that again" with zero performed actions is not a repetition.
        result = outcome.unverified(
            "desktop_agent", "the request was to repeat an action, but no action was "
            "performed because the window already looked finished", app=app)
    _track_finish(tid, result)
    diagnostics.finish(trace, result)
    with _CTX_LOCK:
        mine = _LAST.setdefault(conv, {})
        mine.update(app=app or mine.get("app", ""), goal=goal.split("\n(Follow-up")[0],
                    target=target, result=str(result)[:300], at=time.time())
        while len(_LAST) > 32:      # bounded: oldest conversations drop out
            _LAST.pop(next(iter(_LAST)))
    return result


def _track_start(goal: str, intent: str, app: str, conv: str) -> str:
    """Multi-step objectives appear as a real task (island, workspace, owning
    chat). Quick point/find/open requests stay out of the task list."""
    if intent != "do":
        return ""
    try:
        from core.tasks import desktop
        t = desktop.ensure().track_external(
            goal.split("\n(Follow-up")[0][:800], agent="desktop",
            title=f"Computer: {goal.split(chr(10))[0][:60]}", conversation_id=conv, minutes=3)
        return t["id"]
    except Exception:
        return ""


def _track_finish(tid: str, result: str) -> None:
    if not tid:
        return
    try:
        from core.tasks import desktop
        eng = desktop.engine()
        if eng is None:
            return
        r = str(result)
        status = "done" if r.startswith("status=done") else (
            "cancelled" if "cancelled" in r[:200] else "failed")
        # An unverified objective is reported as not done, never as success.
        eng.external_finish(tid, status, result=r[:600],
                            error="" if status == "done" else r.split("reason=", 1)[-1][:200])
    except Exception:
        pass


def _conversation_id() -> str:
    """Follow-ups resolve against the conversation they were spoken in, so
    "do that again" in Chat B never replays Chat A's objective."""
    try:
        from memory.conversations import store
        return str(store().active() or "")
    except Exception:
        return ""


import threading as _threading
import re as _re
_CTX_LOCK = _threading.Lock()
_BG_LOCK = _threading.Lock()   # one desktop objective at a time (single owner lease)
_LAST: dict = {}
_FOLLOWUP = _re.compile(
    r"\b(that|this|it|the other|second|third|next|previous|again|back|continue|same|"
    r"instead|different approach|what happened|there)\b", _re.I)


_REPEAT = _re.compile(r"\b(again|once more|repeat|one more)\b", _re.I)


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
                t_init = time.monotonic()
                try:
                    planner = agent.codex_text_planner(cancel_event=cancelled, owner_check=check)
                except Exception:
                    planner = None  # local resolution still works without a planner
                init_ms = int((time.monotonic() - t_init) * 1000)
                if planner is not None and callable(log):
                    log("SYS: Semantic planner receives a redacted Accessibility summary "
                        "(control labels/roles only, no screenshot, no field contents).")
                from core import app_menus
                ctx = agent.Context(
                    menus=lambda: app_menus.commands(pid),
                    press_menu=lambda path: app_menus.press(pid, path),
                    observe=lambda: screenview.look_application(pid, app, budget_s=1.5, allow_ocr=False),
                    activate=lambda el: screenact.accessibility_click(
                        el, pid=pid, observer=pointer, allow_background=True),
                    type_text=lambda value, el: screenact.accessibility_type_text(
                        value, pid=pid, observer=pointer),
                    guide=pointer, check=guarded, plan=planner, pause=time.sleep,
                )
                prof = agent.instrument(ctx)
                result = agent.run(goal, intent=intent, target=target, app=app, ctx=ctx, text=text)
                if ctx.objective is not None and callable(log):
                    log(f"SYS: desktop objective trace: {ctx.objective.compact() or 'no steps'}")
                if callable(log):
                    import json as _json
                    log("SYS: desktop objective profile: " + _json.dumps(
                        dict(prof.summary(), planner_init_ms=init_ms), separators=(",", ":")))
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
    # Long objectives must not hold the Live receive loop: the conversation
    # continues and the verified result is delivered when it arrives. Only
    # honoured on Live models that support async calls (core.gemini).
    "behavior": "NON_BLOCKING",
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
