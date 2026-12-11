"""Bounded, redacted, structured observations of one authorized window.

This is the Accessibility-first replacement for "send a screenshot and hope".
It turns a ``screenview.View`` (already scoped to one application PID) into:

* a compact structured observation a planner can reason over, and
* generic, application-agnostic semantic matching of a described control.

Nothing here knows about any particular application. There is no list of
settings panels, no app-specific label table. Controls are discovered from the
live Accessibility tree and matched by their accessible names, identifiers,
roles and spatial label association ("Refresh rate" static text → the popup
button on the same row).

PRIVACY BOUNDARY
    ``planner_payload`` is the only function whose output may leave the
    machine. It never includes editable field values, protected (secure)
    fields, or long static text; it caps the element count; and labels are
    truncated. Controls' boolean state (checked/selected/enabled) and numeric
    slider values are considered safe control state.
"""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass, field
from typing import Iterable, Optional

from core.screenview import Element, View

# Roles a user can be pointed at / that can be activated for navigation.
NAVIGABLE_ROLES = frozenset({"button", "row", "cell", "listitem", "treeitem",
                             "tab", "link", "menuitem"})
# Controls whose activation changes a value. Never pressed while navigating.
STATEFUL_ROLES = frozenset({"checkbox", "radio", "slider", "combobox", "edit"})
CONTAINER_ROLES = frozenset({"window", "dialog", "group", "list", "table",
                             "tree", "toolbar"})
POINTABLE_ROLES = NAVIGABLE_ROLES | STATEFUL_ROLES | {"text", "image", "group"}

# Labels whose activation is consequential regardless of application.
_CONSEQUENTIAL = re.compile(
    r"\b(delete|remove|erase|uninstall|format|reset|restore|sign\s*out|log\s*out|"
    r"quit|shut\s*down|restart|purchase|buy|pay|send|submit|transfer|empty\s+trash|trash|bin|overwrite|replace\s+all|"
    r"discard|revoke|unpair|forget|disconnect|turn\s+off|disable)\b",
    re.IGNORECASE,
)

# Request words that describe *how* to act, not *what* to find. Generic
# English function words only — never application or control names.
_STOP = frozenset("""
a an the my me i to of in on for at by and or please can could would you your
show find where locate point open go navigate highlight explain tell how is are
it this that there here which what change set adjust use using within inside
from with into control controls button option options setting settings menu
pane panel page section item area tab
""".split())

MAX_PLANNER_ELEMENTS = 140
MAX_LABEL = 80
MAX_STATIC_TEXT = 48


def _norm(text: str) -> str:
    text = unicodedata.normalize("NFKC", str(text or "")).casefold()
    text = text.replace("&", " and ")
    return " ".join(re.sub(r"[^\w\s]", " ", text).split())


def _stem(token: str) -> str:
    for suffix in ("ings", "ing", "s"):
        if len(token) > len(suffix) + 2 and token.endswith(suffix):
            token = token[: -len(suffix)]
            break
    if len(token) > 3 and token.endswith("e"):
        token = token[:-1]
    return token


def tokens(text: str) -> list[str]:
    return [_stem(t) for t in _norm(text).split() if t not in _STOP]


def _ident_tokens(identifier: str) -> list[str]:
    # com.apple.settings.sounds / displayAndBrightness / tvDisplayModesSection
    raw = re.sub(r"([a-z])([A-Z])", r"\1 \2", str(identifier or ""))
    parts = re.split(r"[^A-Za-z0-9]+", raw)
    return [_stem(p.casefold()) for p in parts
            if p and p.casefold() not in {"com", "apple", "settings", "section", "app"}]


@dataclass
class Node:
    """One observed element plus derived structure."""
    element: Element
    parent: Optional[int] = None          # eid of the smallest containing container
    label_for: Optional[int] = None       # eid of an associated control (static label → control)
    labelled_by: str = ""                 # static text that names this control
    path: list[str] = field(default_factory=list)


@dataclass
class Observation:
    app: str
    title: str
    pid: int
    window_id: int
    window_rect: tuple
    nodes: dict[int, Node]
    usable: bool
    reason: str = ""
    digest: str = ""

    def element(self, eid: int) -> Optional[Element]:
        node = self.nodes.get(int(eid))
        return node.element if node else None


def _contains(outer: Element, inner: Element) -> bool:
    return (outer.left <= inner.left and outer.top <= inner.top
            and outer.left + outer.width >= inner.left + inner.width
            and outer.top + outer.height >= inner.top + inner.height)


def build(view: View) -> Observation:
    """Derive hierarchy and label association from a scoped AX view."""
    # A partial (budget-limited) AX scan is still real, scoped evidence.
    usable = bool(view is not None and view.elements and (
        (view.source in ("ax", "uia", "atspi") and not view.degraded)
        or "partial" in str(getattr(view, "reason", ""))))
    obs = Observation(app=str(getattr(view, "app", "") or ""),
                      title=str(getattr(view, "title", "") or ""),
                      pid=int(getattr(view, "pid", 0) or 0),
                      window_id=int(getattr(view, "window_id", 0) or 0),
                      window_rect=tuple(getattr(view, "window_rect", (0, 0, 0, 0)) or (0, 0, 0, 0)),
                      nodes={}, usable=usable,
                      reason=str(getattr(view, "reason", "") or ""),
                      digest=str(getattr(view, "stable_digest", "") or getattr(view, "digest", "") or ""))
    if view is None:
        return obs
    elements = list(view.elements)
    for el in elements:
        obs.nodes[el.eid] = Node(element=el)
    containers = [e for e in elements if e.role in CONTAINER_ROLES]
    for el in elements:
        best = None
        for c in containers:
            if c.eid == el.eid or c.depth >= el.depth or not _contains(c, el):
                continue
            if best is None or c.area < best.area or (c.area == best.area and c.depth > best.depth):
                best = c
        if best is not None:
            obs.nodes[el.eid].parent = best.eid
    for node in obs.nodes.values():
        path, cursor, guard = [], node.parent, 0
        while cursor is not None and guard < 12:
            parent = obs.nodes.get(cursor)
            if parent is None:
                break
            if parent.element.label and parent.element.role != "window":
                path.append(parent.element.label[:40])
            cursor, guard = parent.parent, guard + 1
        node.path = list(reversed(path))
    # Spatial label association: a static text naming a control on its row.
    controls = [e for e in elements if e.role in (NAVIGABLE_ROLES | STATEFUL_ROLES)
                and not e.protected]
    for el in elements:
        if el.role != "text" or not el.label or len(el.label) > 60:
            continue
        cy = el.top + el.height / 2
        candidates = []
        for c in controls:
            ccy = c.top + c.height / 2
            if abs(ccy - cy) > max(10, el.height) or c.left < el.left + el.width - 4:
                continue
            same_parent = obs.nodes[c.eid].parent == obs.nodes[el.eid].parent
            # Prefer the row's primary control (a slider/popup/toggle) over
            # tiny step buttons that sit beside it.
            primary = 0 if (c.role in STATEFUL_ROLES or c.width >= 40) else 1
            unnamed = 0 if not c.name or c.name == c.value else 1
            candidates.append((0 if same_parent else 1, primary, unnamed, c.left - el.left, c))
        if candidates:
            candidates.sort(key=lambda row: row[:4])
            target = candidates[0][-1]
            obs.nodes[el.eid].label_for = target.eid
            if not obs.nodes[target.eid].labelled_by:
                obs.nodes[target.eid].labelled_by = el.label[:60]
    return obs


def safe_state(el: Element) -> dict:
    state: dict = {}
    if not el.enabled:
        state["disabled"] = True
    if el.checked is not None:
        state["checked"] = bool(el.checked)
    if el.selected is not None:
        state["selected"] = bool(el.selected)
    if el.focused:
        state["focused"] = True
    if el.role == "slider" and re.fullmatch(r"-?\d+(\.\d+)?", str(el.value or "")):
        state["value"] = el.value
    return state


def _actions_for(el: Element) -> list[str]:
    acts = ["point"]
    if el.protected:
        return acts
    if el.role in NAVIGABLE_ROLES and el.enabled and not _CONSEQUENTIAL.search(el.label or ""):
        acts.append("activate")
    if el.role in STATEFUL_ROLES and el.enabled:
        acts.append("change_value")
    if el.scrollable:
        acts.append("scroll")
    return acts


def describe(obs: Observation, eid: int) -> dict:
    node = obs.nodes[eid]
    el = node.element
    label = el.name or node.labelled_by or ("" if el.role == "edit" else el.value)
    item = {"id": el.eid, "role": el.role, "label": str(label or "")[:MAX_LABEL]}
    if node.labelled_by and node.labelled_by != item["label"]:
        item["labelled_by"] = node.labelled_by
    if el.identifier and not el.protected:
        item["identifier"] = el.identifier[:60]
    if node.path:
        item["in"] = " > ".join(node.path[-3:])[:100]
    item.update(safe_state(el))
    item["actions"] = _actions_for(el)
    item["rect"] = list(el.rect)
    return item


def planner_payload(obs: Observation, *, focus: Iterable[int] = ()) -> dict:
    """The ONLY observation allowed to leave the machine. Redacted and bounded."""
    keep: list[int] = []
    focus = [int(f) for f in focus if int(f) in obs.nodes]
    for eid, node in obs.nodes.items():
        el = node.element
        if el.protected:
            continue
        if el.role in (NAVIGABLE_ROLES | STATEFUL_ROLES):
            if el.label or node.labelled_by or el.identifier:
                keep.append(eid)
        elif el.role == "text" and el.label and len(el.label) <= MAX_STATIC_TEXT:
            keep.append(eid)
        elif el.role in {"tree", "list", "table", "group", "toolbar"} and el.name:
            keep.append(eid)
    ordered = list(dict.fromkeys(focus + keep))[:MAX_PLANNER_ELEMENTS]
    out = []
    for eid in ordered:
        item = describe(obs, eid)
        if obs.nodes[eid].element.role == "text":
            item.pop("actions", None)
        out.append(item)
    return {"app": obs.app[:60], "window": obs.title[:80], "elements": out,
            "truncated": len(keep) > len(ordered)}


@dataclass
class Match:
    eid: int
    score: float
    reason: str


def _wordy(name: str) -> bool:
    """A real word-label of its own (e.g. 'Unpin chat'), not a value like '1.5×'."""
    return bool(re.search(r"[^\W\d_]{2,}", name or ""))


def match(obs: Observation, query: str, *, roles: Optional[set[str]] = None,
          limit: int = 5) -> list[Match]:
    """Generic semantic match of a described control against the live tree.

    Scores accessible name, the static label that names a control, and the
    native identifier. A static-text hit is redirected to the control it
    labels when one exists, so "refresh rate" resolves to the actual popup
    rather than to the caption beside it.
    """
    wanted = tokens(query)
    phrase = " ".join(wanted)
    if not wanted:
        return []
    results: dict[int, Match] = {}
    for eid, node in obs.nodes.items():
        el = node.element
        if el.protected or el.role in {"window", "scrollbar", "other"}:
            continue
        if el.width < 2 or el.height < 2:
            continue
        names = [el.name, node.labelled_by]
        if el.role != "edit":
            names.append(el.value if el.role in {"text"} else "")
        best, why = 0.0, ""
        for name in filter(None, names):
            have = tokens(name)
            if not have:
                continue
            joined = " ".join(have)
            if joined == phrase:
                score = 1.0
            else:
                overlap = len(set(wanted) & set(have))
                if not overlap:
                    continue
                recall = overlap / len(set(wanted))
                precision = overlap / len(set(have))
                score = 0.75 * recall + 0.2 * precision
                if phrase and phrase in joined:
                    score = max(score, 0.85)
            if (name is node.labelled_by and el.role in {"button", "link"} and _wordy(el.name)
                    and not set(tokens(el.name)) & set(wanted)):
                # A control with its own unrelated name (e.g. "Unpin chat") only
                # borrowed this caption from a neighbour; it is not the target.
                score -= 0.15
            if score > best:
                best, why = score, f"label '{name[:40]}'"
        ident = set(_ident_tokens(el.identifier))
        if ident and set(wanted) <= ident and best < 0.8:
            best, why = 0.8, "identifier"
        if best <= 0:
            continue
        target = eid
        labelled = obs.nodes[node.label_for].element if node.label_for is not None else None
        if (el.role == "text" and labelled is not None
                and (labelled.role not in {"button", "link"} or not _wordy(labelled.name)
                     or set(tokens(labelled.name)) & set(wanted))):
            # Only redirect a caption to a control that has no name of its own or
            # shares it; a neighbouring "Unpin chat" button is not this item.
            target = node.label_for
            why += " (labels its control)"
            best += 0.02
        target_el = obs.nodes[target].element
        if roles and target_el.role not in roles:
            continue
        if target_el.role in (NAVIGABLE_ROLES | STATEFUL_ROLES):
            best += 0.03          # prefer the actionable control over its caption
        if not target_el.enabled:
            best -= 0.05
        prior = results.get(target)
        if prior is None or best > prior.score:
            results[target] = Match(target, round(best, 3), why)
    ranked = sorted(results.values(), key=lambda m: (-m.score, m.eid))
    return ranked[:limit]


def resolve(obs: Observation, query: str, *, roles: Optional[set[str]] = None,
            threshold: float = 0.7) -> tuple[Optional[Match], list[Match]]:
    """Return (unique confident match, all candidates). Ambiguity → (None, cands)."""
    ranked = match(obs, query, roles=roles)
    strong = [m for m in ranked if m.score >= threshold]
    if not strong:
        return None, ranked
    top = strong[0]
    close = [m for m in strong[1:] if top.score - m.score < 0.05]
    if not close:
        return top, ranked
    top_label = obs.nodes[top.eid].element.label.casefold()
    if any(obs.nodes[m.eid].element.label.casefold() != top_label for m in close):
        return None, strong
    # Several controls share the exact same name (e.g. a toolbar "Accept
    # changes" plus one per file). Picking by element order clicked an
    # arbitrary copy. Only pick when one is clearly the primary control
    # (at least twice the area of every other copy); otherwise it's ambiguous.
    twins = [top] + close
    by_area = sorted(twins, key=lambda m: -obs.nodes[m.eid].element.area)
    first, second = (obs.nodes[by_area[0].eid].element, obs.nodes[by_area[1].eid].element)
    if first.area >= 2 * max(second.area, 1):
        return by_area[0], ranked
    return None, twins


def target_effect(before: Observation, after: Observation, el: Element) -> str:
    """What observably happened to *this* control after activating it.

    Whole-window change is not evidence: live apps (editors streaming text,
    chats, clocks) change constantly. Returns '' when nothing about the target
    itself changed.
    """
    if not after.usable:
        return ""
    same = [n.element for n in after.nodes.values()
            if n.element.role == el.role and n.element.label == el.label]
    exact = [e for e in same if e.rect == el.rect]
    if not exact:
        return "the control went away" if not same else "the control moved"
    now = exact[0]
    if now.checked != el.checked:
        return "its on/off state changed"
    if bool(now.selected) != bool(el.selected):
        return "it became selected" if now.selected else "it was deselected"
    if now.enabled != el.enabled:
        return "it became disabled" if not now.enabled else "it became enabled"
    before_twins = sum(1 for n in before.nodes.values()
                       if n.element.role == el.role and n.element.label == el.label)
    if len(same) < before_twins:
        return "matching controls were removed"
    if after.title != before.title:
        return "the window changed"
    return ""


def is_consequential(el: Element) -> bool:
    return bool(_CONSEQUENTIAL.search(el.label or "")) or el.role in STATEFUL_ROLES


def summary(obs: Observation, *, limit: int = 40) -> dict:
    """Local semantic explanation of the window (roles, sections, controls)."""
    sections, controls = [], []
    for eid, node in obs.nodes.items():
        el = node.element
        if el.protected:
            continue
        if el.role in {"group", "tree", "list", "toolbar", "table"} and el.name:
            sections.append(el.name[:60])
        elif el.role in (NAVIGABLE_ROLES | STATEFUL_ROLES) and (el.name or node.labelled_by):
            d = describe(obs, eid)
            d.pop("rect", None)
            controls.append(d)
    selected = [obs.nodes[e].element.label for e in obs.nodes
                if obs.nodes[e].element.selected and obs.nodes[e].element.label]
    return {"app": obs.app, "window": obs.title,
            "sections": list(dict.fromkeys(sections))[:15],
            "selected": selected[:5], "controls": controls[:limit],
            "control_count": len(controls)}
