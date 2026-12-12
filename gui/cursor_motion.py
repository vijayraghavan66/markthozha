"""Qt-free motion and choreography for the Thozha Pointer ghost cursor.

Two pieces, both pure so they can be tested without a display:

* :class:`Spring2D` — a critically-damped spring integrated with the real
  frame delta (frame-rate independent). It gives natural acceleration and
  deceleration and continues smoothly from its current velocity when the
  target changes mid-flight, so the cursor travels continuously between real
  targets instead of teleporting.
* :class:`Choreographer` — a bounded queue of visual beats. Native
  Accessibility actions can complete in a few milliseconds; without a queue
  each event instantly replaced the previous one and the owner never saw the
  movement. Each beat is shown for at least a minimum dwell. The queue is
  bounded: when it overflows, intermediate *movement-only* beats are dropped,
  never completed/failed actions. Animation never delays native input — the
  dispatcher has already acted when a ``dispatched`` beat is enqueued.

Event kinds (the only vocabulary the overlay renders):

``discovered``  verified target found (observation)
``point``       pointing at a verified target, no input
``highlight``   persistent outline of a verified target, no input
``intent``      an action about to be attempted (drawn dashed, "About to …")
``dispatched``  input actually delivered (click ripple)
``failed``      attempted action failed (red, "Couldn't …")
``type``        text delivered to a field (typing indicator, never contents)
``scroll``      scroll delivered (scroll chevrons)
``cancel``      cancellation — clears immediately
"""
from __future__ import annotations

import math
from collections import deque
from dataclasses import dataclass, field
from typing import Optional

KINDS = ("discovered", "point", "highlight", "intent", "dispatched",
         "failed", "type", "scroll", "cancel")
# Beats that report something that really happened (or failed) — never dropped.
_FACTUAL = {"dispatched", "failed", "type", "scroll"}


@dataclass
class CursorSettings:
    """User-configurable appearance and timing."""

    size: float = 1.0                 # arrow scale, 0.6 – 2.0
    accent: tuple = (10, 132, 255)    # macOS system blue
    speed: float = 1.0                # >1 faster spring
    demo: bool = False                # demonstration-speed mode
    reduced_motion: bool = False      # no travel/pulse, crossfade only
    min_dwell: float = 0.38           # seconds each beat stays before the next
    demo_dwell: float = 1.25
    hold: float = 3.5                 # linger after last factual beat
    guidance_hold: float = 9.0        # linger after point/highlight
    max_queue: int = 8

    def clamp(self) -> "CursorSettings":
        self.size = max(0.6, min(2.0, float(self.size)))
        self.speed = max(0.3, min(3.0, float(self.speed)))
        self.max_queue = max(2, min(32, int(self.max_queue)))
        return self

    @property
    def dwell(self) -> float:
        return self.demo_dwell if self.demo else self.min_dwell

    @property
    def stiffness(self) -> float:
        # Natural frequency (rad/s). Demo mode travels visibly slower.
        base = 13.0 * self.speed
        return base * (0.55 if self.demo else 1.0)


class Spring2D:
    """Critically damped spring toward a target, exact for any frame delta."""

    def __init__(self, x: float = 0.0, y: float = 0.0, omega: float = 13.0):
        self.x, self.y = float(x), float(y)
        self.vx = self.vy = 0.0
        self.tx, self.ty = float(x), float(y)
        self.omega = float(omega)

    def snap(self, x: float, y: float) -> None:
        self.x = self.tx = float(x)
        self.y = self.ty = float(y)
        self.vx = self.vy = 0.0

    def target(self, x: float, y: float) -> None:
        self.tx, self.ty = float(x), float(y)

    def step(self, dt: float) -> None:
        # Closed-form critically damped solution: stable at any dt (a 200 ms
        # main-thread stall cannot overshoot or explode).
        dt = max(0.0, min(0.25, float(dt)))
        w = self.omega
        e = math.exp(-w * dt)
        for axis in ("x", "y"):
            pos = getattr(self, axis)
            vel = getattr(self, "v" + axis)
            goal = getattr(self, "t" + axis)
            d = pos - goal
            c = vel + w * d
            new_d = (d + c * dt) * e
            new_v = (vel - w * c * dt) * e
            setattr(self, axis, goal + new_d)
            setattr(self, "v" + axis, new_v)

    @property
    def settled(self) -> bool:
        return (abs(self.x - self.tx) < 0.5 and abs(self.y - self.ty) < 0.5
                and abs(self.vx) < 5 and abs(self.vy) < 5)

    @property
    def speed(self) -> float:
        return math.hypot(self.vx, self.vy)


@dataclass
class Beat:
    kind: str
    x: float
    y: float
    label: str = ""
    rect: Optional[tuple] = None
    step: str = ""                    # guidance instruction, e.g. "Step 2 of 3"
    created: float = 0.0
    started: float = 0.0              # when it became the active beat

    @property
    def factual(self) -> bool:
        return self.kind in _FACTUAL

    @property
    def guidance(self) -> bool:
        return self.kind in {"point", "highlight", "discovered"}


@dataclass
class Choreographer:
    settings: CursorSettings = field(default_factory=CursorSettings)
    queue: deque = field(default_factory=deque)
    active: Optional[Beat] = None
    dropped: int = 0

    def push(self, beat: Beat, now: float) -> None:
        if beat.kind == "cancel":
            self.cancel()
            return
        beat.created = now
        self.queue.append(beat)
        limit = self.settings.max_queue
        while len(self.queue) > limit:
            # Drop the oldest non-factual beat; if all are factual, the oldest.
            for i, queued in enumerate(self.queue):
                if not queued.factual:
                    del self.queue[i]
                    break
            else:
                self.queue.popleft()
            self.dropped += 1

    def cancel(self) -> None:
        self.queue.clear()
        self.active = None

    def advance(self, now: float) -> Optional[Beat]:
        """Promote the next beat once the active one has had its dwell.

        Returns the newly-active beat (or None when nothing changed).
        """
        if not self.queue:
            return None
        if self.active is not None:
            dwell = self.settings.dwell
            if self.settings.reduced_motion:
                dwell = min(dwell, 0.25)
            # Catch up when a burst is backed up so the cursor never lags
            # seconds behind real input: halve dwell for each queued beat > 2.
            backlog = len(self.queue)
            if backlog > 2 and not self.settings.demo:
                dwell /= (backlog - 1)
            if now - self.active.started < dwell:
                return None
        beat = self.queue.popleft()
        beat.started = now
        self.active = beat
        return beat

    def expired(self, now: float) -> bool:
        if self.active is None or self.queue:
            return False
        hold = self.settings.guidance_hold if self.active.guidance else self.settings.hold
        return now - self.active.started > hold

    @property
    def idle(self) -> bool:
        return self.active is None and not self.queue


def normalize_event(event) -> Optional[Beat]:
    """Translate legacy observer mappings into a Beat, or None to ignore.

    Accepted inputs (all existing producers keep working):
    * screenact milestones ``{"phase": click|type|scroll|…, "delivered": True}``
    * guidance ``{"phase": point|highlight|explain, "observed": True, "rect": …}``
    * desktop-agent ``{"phase": "dispatched", "action": "click", …}``
    * new ``{"kind": <KINDS>, …}``
    Proposed/undelivered input is never rendered as completed.
    """
    if not hasattr(event, "get"):
        return None
    kind = str(event.get("kind") or "")
    phase = str(event.get("phase") or "")
    if not kind:
        if phase in {"clear", "cancel"}:
            kind = "cancel"
        elif phase in {"point", "explain"}:
            kind = "point" if event.get("observed") is True and not event.get("delivered") else ""
        elif phase == "highlight":
            kind = "highlight" if event.get("observed") is True and not event.get("delivered") else ""
        elif phase == "dispatched":
            action = str(event.get("action") or "click")
            kind = {"type": "type", "scroll": "scroll"}.get(action, "dispatched")
        elif phase in {"click", "right_click", "double_click", "down", "up"}:
            kind = "dispatched" if event.get("delivered") is True else ""
        elif phase in {"type", "scroll"}:
            kind = phase if event.get("delivered") is True else ""
        elif phase in {"move", "hover", "drag_move"}:
            kind = "point" if event.get("delivered") is True else ""
        elif phase == "failed":
            kind = "failed"
        elif phase == "intent":
            kind = "intent"
    if kind not in KINDS:
        return None
    if kind == "cancel":
        return Beat("cancel", 0, 0)
    try:
        x, y = float(event["x"]), float(event["y"])
    except (KeyError, TypeError, ValueError):
        return None
    if not (math.isfinite(x) and math.isfinite(y)):
        return None
    rect = event.get("rect")
    rect_t = None
    if isinstance(rect, (list, tuple)) and len(rect) == 4:
        try:
            rect_t = tuple(int(v) for v in rect)
        except (TypeError, ValueError):
            rect_t = None
        if rect_t and (rect_t[2] <= 0 or rect_t[3] <= 0 or rect_t[2] > 4000 or rect_t[3] > 4000):
            rect_t = None
    label = str(event.get("label") or event.get("target") or "")
    if kind == "type":
        label = ""  # never show typed contents or field values
    label = " ".join(label.split())[:48]
    step = " ".join(str(event.get("step") or "").split())[:80]
    return Beat(kind, x, y, label, rect_t, step)


VERBS = {"discovered": "Found", "point": "Here", "highlight": "Look here",
         "intent": "About to click", "dispatched": "Clicked", "failed": "Couldn't reach",
         "type": "Typing", "scroll": "Scrolling"}


def caption(beat: Beat) -> str:
    verb = VERBS.get(beat.kind, "")
    return f"{verb} · {beat.label}" if beat.label and verb else (verb or beat.label)
