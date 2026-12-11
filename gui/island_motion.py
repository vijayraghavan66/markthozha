"""Pure (Qt-free) logic for the Thozha island: hover state machine, display
state precedence and spring physics.  Kept separate so it can be tested
deterministically and so no timing rule lives scattered inside paint code.
"""
from __future__ import annotations

import math


# ── springs ─────────────────────────────────────────────────────────────────

class Spring:
    """Damped spring with fixed-substep integration.

    * frame-rate independent: the same wall-clock dt gives the same motion at
      60 Hz or 120 Hz (internally integrated at <=4 ms steps);
    * retargeting keeps the current velocity, so reversals mid-flight are
      continuous instead of restarting;
    * ``zeta`` < 1 allows a small overshoot (used only when expanding).
    """

    H = 1.0 / 250.0

    def __init__(self, value: float, stiffness: float = 420.0, zeta: float = 1.0):
        self.value = self.target = float(value)
        self.vel = 0.0
        self.k = float(stiffness)
        self.zeta = float(zeta)

    def set(self, target: float, zeta: float | None = None):
        self.target = float(target)
        if zeta is not None:
            self.zeta = float(zeta)

    def snap(self, value: float | None = None):
        if value is not None:
            self.target = float(value)
        self.value, self.vel = self.target, 0.0

    @property
    def settled(self) -> bool:
        return self.value == self.target and self.vel == 0.0

    def step(self, dt: float) -> bool:
        if self.settled:
            return False
        dt = max(0.0, min(dt, 0.064))       # survive a stalled frame without exploding
        n = max(1, math.ceil(dt / self.H))
        h = dt / n
        c = 2.0 * self.zeta * math.sqrt(self.k)
        for _ in range(n):
            a = -self.k * (self.value - self.target) - c * self.vel
            self.vel += a * h
            self.value += self.vel * h
        if abs(self.value - self.target) < 0.02 and abs(self.vel) < 0.5:
            self.value, self.vel = self.target, 0.0
            return False
        return True


# ── hover / pin interaction ─────────────────────────────────────────────────

class HoverMachine:
    """Single source of truth for whether Mini Thozha is open.

    States: rest → arming (hover delay) → open ⇄ closing (grace) → rest,
    plus pinned (click) which ignores the pointer until unpinned / Escape.

    ``inside`` must be computed by the caller against *stable* regions (the
    target rects, not the animated shape) so that the shape changing size can
    never cause a leave → collapse → enter → expand loop.
    """

    REST, ARMING, OPEN, CLOSING, PINNED = "rest", "arming", "open", "closing", "pinned"

    def __init__(self, delay: float = 0.12, grace: float = 0.38):
        self.delay = delay
        self.grace = grace
        self.state = self.REST
        self._t0 = 0.0
        self._suppress = False     # after Escape: no reopen until the pointer leaves

    @property
    def is_open(self) -> bool:
        return self.state in (self.OPEN, self.CLOSING, self.PINNED)

    @property
    def pinned(self) -> bool:
        return self.state == self.PINNED

    def update(self, now: float, inside: bool, focused: bool = False) -> bool:
        if not inside:
            self._suppress = False
        s = self.state
        if s == self.REST:
            if inside and not self._suppress:
                self.state, self._t0 = self.ARMING, now
                if self.delay <= 0:
                    self.state = self.OPEN
        elif s == self.ARMING:
            if not inside:
                self.state = self.REST
            elif now - self._t0 >= self.delay:
                self.state = self.OPEN
        elif s == self.OPEN:
            if not (inside or focused):
                self.state, self._t0 = self.CLOSING, now
        elif s == self.CLOSING:
            if inside or focused:
                self.state = self.OPEN
            elif now - self._t0 >= self.grace:
                self.state = self.REST
        return self.is_open

    def click(self, inside: bool = True):
        if self.state == self.PINNED:
            self.state = self.OPEN if inside else self.CLOSING
        else:
            self.state = self.PINNED
            self._suppress = False

    def escape(self):
        self.state = self.REST
        self._suppress = True

    def force_open(self):
        if self.state != self.PINNED:
            self.state = self.OPEN


# ── display-state precedence ────────────────────────────────────────────────

PRECEDENCE = ("approval", "listening", "speaking", "thinking", "done",
              "working", "offline", "collapsed")


def display_state(*, approval: bool, conversation: str | None, done: bool,
                  tasks: int, offline: bool) -> str:
    """Pick what the compact island shows when several things are true.

    approval > live conversation > completion flash > background work >
    disconnected > resting.  Tasks still running during conversation are
    shown as a small shoulder badge by the painter, not by changing state."""
    if approval:
        return "approval"
    if conversation in ("listening", "speaking", "thinking"):
        return conversation
    if done:
        return "done"
    if tasks:
        return "working"
    if offline:
        return "offline"
    return "collapsed"
