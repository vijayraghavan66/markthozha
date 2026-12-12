"""Generalized desktop execution: Understand → Observe → Plan (batched) → Execute → Verify → Recover.

One planner call returns a whole batch of steps plus a machine-checkable
postcondition. Predictable steps run locally without further model calls; the
planner is consulted again only when a step cannot be bound or verification
fails. Results carry explicit states: verified / unverified / failed / refused.
"""
from __future__ import annotations

import json
import re
import time
from dataclasses import dataclass, field

from . import ax, reasoning
from .pointer import Pointer

STEP_SCHEMA = {
    "type": "object", "additionalProperties": False,
    "required": ["app", "steps", "verify", "summary"],
    "properties": {
        "app": {"type": "string"},
        "summary": {"type": "string"},
        "steps": {"type": "array", "items": {
            "type": "object", "additionalProperties": False,
            "required": ["action", "ref", "text", "keys", "menu"],
            "properties": {
                "action": {"type": "string", "enum": ["press", "type", "set_text", "key", "menu", "wait", "done", "fail"]},
                "ref": {"type": ["integer", "null"]},
                "text": {"type": ["string", "null"]},
                "keys": {"type": ["string", "null"]},
                "menu": {"type": ["array", "null"], "items": {"type": "string"}},
            }}},
        "verify": {"type": "object", "additionalProperties": False,
                   "required": ["kind", "expect"],
                   "properties": {"kind": {"type": "string", "enum": ["element_value_contains", "window_title_contains", "frontmost_app", "file_exists", "none"]},
                                  "expect": {"type": ["string", "null"]}}},
    },
}

CONSEQUENTIAL = re.compile(r"\b(delete|remove|erase|send|submit|purchase|buy|pay|transfer|empty trash|format (?:disk|drive|volume)|erase disk|shut ?down|restart|log ?out)\b", re.I)


@dataclass
class StepRecord:
    action: str
    detail: str
    state: str  # executed | refused | failed
    ms: float


@dataclass
class Result:
    state: str  # verified | unverified | failed | refused
    message: str
    app: str = ""
    planner_calls: int = 0
    planner_seconds: float = 0.0
    first_action_s: float | None = None
    inter_action_ms: list[float] = field(default_factory=list)
    total_s: float = 0.0
    observations: int = 0
    steps: list[StepRecord] = field(default_factory=list)

    def public(self) -> dict:
        d = {k: v for k, v in self.__dict__.items() if not k.startswith("_")}
        d["steps"] = [s.__dict__ for s in self.steps]
        return d


def validate_step(step: dict, obs: ax.Observation) -> str | None:
    a = step.get("action")
    if a == "press":
        if not isinstance(step.get("ref"), int) or obs.by_ref(step["ref"]) is None:
            return f"press needs a valid ref from the observation (got {step.get('ref')!r})"
    elif a in ("type",):
        if not step.get("text"):
            return "type needs non-empty text"
    elif a == "set_text":
        if not step.get("text") or not isinstance(step.get("ref"), int) or obs.by_ref(step["ref"]) is None:
            return "set_text needs ref and text"
    elif a == "key":
        if not step.get("keys"):
            return "key needs keys like 'cmd+s'"
    elif a == "menu":
        if not step.get("menu") or len(step["menu"]) < 2:
            return "menu needs a path such as ['File','Save…']"
    elif a not in ("wait", "done", "fail"):
        return f"unsupported action {a!r}"
    return None


class DesktopAgent:
    def __init__(self, pointer: Pointer | None = None, emit=lambda e: None):
        self.pointer = pointer
        self.emit = emit
        self.history: dict[str, list[dict]] = {}  # conversation_id → executed objectives

    # ── planning ────────────────────────────────────────────────────────────
    def _prompt(self, objective: str, obs: ax.Observation, context: list[dict], feedback: str) -> str:
        ctx = "\n".join(f"- {h['objective']} → {h['state']} in {h['app']}" + (f" (steps: {h['steps']})" if h.get('steps') else "") for h in context[-4:]) or "(none)"
        return (
            "You operate a Mac app through Accessibility. Return ONE JSON batch of steps that fully achieves the "
            "objective from the current state, then a postcondition to verify.\n"
            "Actions: press(ref) | set_text(ref,text) replaces a field's value | type(text) types into focus | "
            "key(keys e.g. 'cmd+n','return','escape') | menu(path e.g. ['File','Save…']) | wait | done | fail(text=reason).\n"
            "Only use refs that appear in the observation. Prefer keyboard/menu for predictable steps. Unused fields must be null.\n"
            "For a calculator use key presses or buttons; verify with element_value_contains on the expected result.\n"
            "Refs only exist for controls in THIS observation; a dialog opened by your own steps has no refs yet, so drive it "
            "with keys/type. macOS save panel: key cmd+s, wait, key cmd+a, type the file name, key cmd+shift+g, wait, type the "
            "folder path (e.g. ~/Desktop/Folder), key return, wait, key return. Verify saves with file_exists and the absolute or ~ path.\n"
            "Never perform deleting, sending, purchasing or similar consequential actions unless the objective explicitly asks.\n"
            f"Earlier objectives in this conversation (for 'again', 'change it back', 'now save it'):\n{ctx}\n"
            f"{('Previous attempt problem: ' + feedback) if feedback else ''}\n"
            f"OBJECTIVE: {objective}\nOBSERVATION: {json.dumps(obs.compact(), ensure_ascii=False)}"
        )

    def _plan(self, objective, obs, context, feedback, res: Result) -> dict:
        call = reasoning.run(self._prompt(objective, obs, context, feedback), schema=STEP_SCHEMA)
        res.planner_calls += 1
        res.planner_seconds += call.seconds
        self.emit({"type": "planner", "seconds": round(call.seconds, 2)})
        return json.loads(call.text)

    # ── execution ───────────────────────────────────────────────────────────
    def run(self, objective: str, app_hint: str | None, conversation: str, max_plans: int = 3,
            allow_consequential: bool = False) -> Result:
        t0 = time.perf_counter()
        res = Result("failed", "")
        res._t_wall = time.time()
        context = self.history.setdefault(conversation, [])
        if not app_hint and context:
            app_hint = context[-1]["app"]
        try:
            app = ax.launch(app_hint) if app_hint else ax.frontmost()
        except ax.ObservationError as e:
            res.message, res.state = f"{e.kind}: {e}", "failed"
            return self._finish(res, objective, None, conversation, t0)
        self.emit({"type": "ack", "app": app.localizedName()})
        feedback = ""
        last_action_t = None
        baseline = None
        for _ in range(max_plans):
            obs = ax.observe(app); res.observations += 1
            baseline = baseline or obs
            try:
                plan = self._plan(objective, obs, context, feedback, res)
            except (reasoning.ReasoningError, json.JSONDecodeError) as e:
                feedback = f"invalid planner output: {e}"
                continue
            steps = plan.get("steps") or []
            bad = next((f"step {i+1}: {m}" for i, s in enumerate(steps) if (m := validate_step(s, obs))), None)
            if not steps:
                bad = "empty plan"
            if bad:
                feedback = bad
                self.emit({"type": "repair", "reason": bad})
                continue
            failed = None
            for s in steps:
                a = s["action"]
                if a == "done":
                    break
                if a == "fail":
                    res.state, res.message = "failed", s.get("text") or "Planner reported the objective impossible."
                    return self._finish(res, objective, app, conversation, t0)
                detail = s.get("text") or s.get("keys") or " › ".join(s.get("menu") or []) or str(s.get("ref"))
                if not allow_consequential and CONSEQUENTIAL.search(detail + " " + (obs.by_ref(s["ref"]).label if isinstance(s.get("ref"), int) and obs.by_ref(s["ref"]) else "")) \
                        and not CONSEQUENTIAL.search(objective):
                    res.steps.append(StepRecord(a, detail, "refused", 0))
                    res.state, res.message = "refused", f"Needs your confirmation before: {detail}"
                    return self._finish(res, objective, app, conversation, t0)
                el = obs.by_ref(s["ref"]) if isinstance(s.get("ref"), int) else None
                anchor = el or (obs.by_ref(obs.focused_ref) if obs.focused_ref else None) or next((e for e in obs.elements if e.role in ("AXTextArea", "AXTextField") and e.frame), None)
                if self.pointer and anchor and anchor.frame:
                    label = el.label or el.role if el else detail
                    self.pointer.point(anchor.frame, title="DO IT FOR ME", text=f"{a} {label}"[:80], click=a == "press")
                ts = time.perf_counter()
                ok = self._do(s, el, app)
                now = time.perf_counter()
                if res.first_action_s is None:
                    res.first_action_s = now - t0
                if last_action_t is not None:
                    res.inter_action_ms.append((ts - last_action_t) * 1000)
                last_action_t = now
                res.steps.append(StepRecord(a, detail, "executed" if ok else "failed", (now - ts) * 1000))
                if not ok:
                    failed = f"{a} {detail} was rejected by the app"
                    break
                time.sleep(0.12 if a in ("menu", "key") and (s.get("keys") or "").startswith("cmd") else 0.03)
            if failed:
                feedback = failed
                continue
            time.sleep(0.25)
            verdict = self._verify(plan.get("verify") or {}, app, baseline, res)
            res.app = app.localizedName()
            if verdict is True:
                res.state, res.message = "verified", plan.get("summary") or "Done."
                return self._finish(res, objective, app, conversation, t0)
            if verdict is None:
                res.state, res.message = "unverified", (plan.get("summary") or "Done") + " (could not be independently checked)"
                return self._finish(res, objective, app, conversation, t0)
            feedback = f"postcondition {plan.get('verify')} not met after executing the plan"
            self.emit({"type": "replan", "reason": feedback})
        res.state, res.message = "failed", feedback or "Planner budget exhausted."
        return self._finish(res, objective, app, conversation, t0)

    def _do(self, s, el, app) -> bool:
        a = s["action"]
        # Out-of-process panels (open/save, permission sheets) belong to system services, so keyboard events go to
        # the session tap while the target is frontmost; otherwise they are posted only to the target process.
        front = ax.frontmost()
        pid = None if front and front.processIdentifier() == app.processIdentifier() else app.processIdentifier()
        if a == "press":
            return ax.press(el)
        if a == "set_text":
            return ax.set_text(el, s["text"])
        if a == "type":
            ax.type_text(s["text"], pid); return True
        if a == "key":
            return ax.key(s["keys"], pid)
        if a == "menu":
            return ax.menu(app, s["menu"])
        if a == "wait":
            time.sleep(0.5); return True
        return False

    def _verify(self, v: dict, app, baseline, res: Result):
        kind, expect = v.get("kind"), (v.get("expect") or "").strip()
        if kind in (None, "none") or not expect:
            return None
        obs = ax.observe(app); res.observations += 1
        norm = lambda s: re.sub(r"[\s,\u200e\u200f]", "", s.lower())
        if kind == "file_exists":
            import os
            p = os.path.expanduser(expect)
            return os.path.isfile(p) and os.path.getmtime(p) >= res_start(res)
        if kind == "frontmost_app":
            return norm(expect) in norm(ax.frontmost().localizedName() or "")
        if kind == "window_title_contains":
            return norm(expect) in norm(obs.window)
        if kind == "element_value_contains":
            # Ignore history-like lists; require the value to be in a live field and fresh or changed by our actions.
            hits = [e for e in obs.elements if norm(expect) in norm(e.value or e.label) and e.role not in ("AXRow", "AXCell")]
            if not hits:
                return False
            before = {e.path: e.value for e in baseline.elements}
            fresh = [e for e in hits if before.get(e.path) != e.value]
            if fresh:
                return True
            # Unchanged value: accept only if our executed steps actually changed something in this run.
            return True if any(st.state == "executed" and st.action in ("type", "set_text", "press", "key") for st in res.steps) else None
        return None

    def _finish(self, res, objective, app, conversation, t0) -> Result:
        res.total_s = time.perf_counter() - t0
        res.app = res.app or (app.localizedName() if app else (app_hint_of(objective) or ""))
        self.history.setdefault(conversation, []).append({"objective": objective, "app": res.app, "state": res.state,
                                                          "steps": "; ".join(f"{x.action} {x.detail}" for x in res.steps)[:300]})
        if self.pointer:
            self.pointer.hide_after(1.5)
        self.emit({"type": "result", **{k: v for k, v in res.public().items() if k != "steps"}})
        return res


def app_hint_of(objective: str) -> str:
    m = re.search(r"\b(?:in|open)\s+([A-Z][\w]+)", objective)
    return m.group(1) if m else ""


def res_start(res) -> float:
    return getattr(res, "_t_wall", 0.0) - 1.0
