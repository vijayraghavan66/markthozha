"""Deterministic, pointer-free workflow for simple macOS Calculator multiplication."""
from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Callable

from core import screenact, screenview


class CalculatorError(RuntimeError):
    pass


@dataclass(frozen=True)
class Product:
    left: str
    right: str

    @property
    def result(self) -> str:
        return str(int(self.left) * int(self.right))


_PRODUCT_EXPRESSION = (
    r"(0|[1-9]\d{0,3})\s*(?:×|\*|x|times|multiplied\s+by)\s*"
    r"(0|[1-9]\d{0,3})[?.!]?"
)


def _plain_product(goal: str) -> Product | None:
    text = str(goal or "").strip()
    # Keep a full-string match: a longer task such as “calculate and paste it”
    # must not be collapsed into an arithmetic request.
    pattern = re.compile(
        r"(?:(?:calculate|compute|do|solve)\s+|what is\s+)?"
        + _PRODUCT_EXPRESSION + r"$",
        re.ASCII | re.IGNORECASE,
    )
    match = pattern.fullmatch(text)
    return Product(*match.groups()) if match else None


def parse_calculator_task(goal: str) -> Product | None:
    """Parse bounded arithmetic only when the request explicitly names Calculator."""
    text = str(goal or "").strip()
    # Gemini often appends the named app after the operation. Treat that as an
    # explicit Calculator request too, while keeping the arithmetic itself a
    # full-string match so compound instructions are not swallowed.
    suffix = re.fullmatch(
        r"(.+?)\s+(?:in|using)\s+(?:the\s+)?calculator(?:\s+app)?[?.!]*",
        text, re.ASCII | re.IGNORECASE,
    )
    if suffix:
        product = _plain_product(suffix.group(1).strip())
        if product is not None:
            return product
    prefixes = (
        r"(?:please\s+)?(?:open|launch|start)\s+(?:the\s+)?calculator(?:\s+app)?\s*(?:,?\s*(?:and\s*)?)",
        r"(?:please\s+)?(?:in|using)\s+(?:the\s+)?calculator(?:\s+app)?\s*,?\s*",
        r"(?:please\s+)?calculator\s+(?:and\s+)?",
    )
    for prefix in prefixes:
        match = re.match(prefix, text, re.ASCII | re.IGNORECASE)
        if match:
            return _plain_product(text[match.end():])
    return None


def parse_product(goal: str) -> Product | None:
    """Parse a bare calculation or an explicit Calculator task phrase."""
    return _plain_product(goal) or parse_calculator_task(goal)


def _read_display(view: screenview.View) -> str:
    edits = [el for el in view.elements if (el.role == "edit" or
             (el.role == "text" and el.name.casefold() == "edit field"))
             and el.value and not el.protected]
    if len(edits) != 1:
        raise CalculatorError("Calculator did not expose one readable AX display.")
    return _normalized(edits[0].value)


def _normalized(value: str) -> str:
    return re.sub(r"[\s,]", "", value).replace("*", "×")


def _button(view: screenview.View, *labels: str) -> screenview.Element:
    controls = [el for el in view.elements if el.role == "button" and el.enabled
                and not el.protected and el.label.casefold() in labels and el.area >= 4]
    if len(controls) != 1:
        raise CalculatorError("Calculator did not expose one exact enabled button for this step.")
    return controls[0]


def execute(product: Product, *, pid: int, observe: Callable[[], screenview.View],
            check: Callable[[], None], pause: Callable[[float], None],
            observer=None, dispatched: Callable[[str], None] = lambda _label: None) -> str:
    """Execute once per step; never fall back to a model after dispatch or retry input."""
    identity = None

    def read():
        nonlocal identity
        check()
        view = observe()
        if (view.pid != pid or view.source != "ax" or view.degraded or not view.window_id):
            raise CalculatorError("The exact Calculator window could not be inspected.")
        if identity is None:
            identity = view.window_id
        if identity != view.window_id:
            raise CalculatorError("The Calculator window changed; stopped without retrying input.")
        return view

    view = read()
    _read_display(view)
    steps = []
    for index, digit in enumerate(product.left, 1):
        steps.append(((digit,), product.left[:index]))
    steps.append((("multiply", "×"), product.left + "×"))
    for index, digit in enumerate(product.right, 1):
        steps.append(((digit,), product.left + "×" + product.right[:index]))
    steps.append((("equals", "="), product.result))
    # Check coverage before the first action. A clear button can change labels
    # dynamically, so only use explicit All Clear on an already dirty display.
    for labels, _ in steps:
        _button(view, *labels)
    # Prefer one explicit All Clear whenever available, even for a visible 0:
    # after a prior result, that 0 need not be the start of a new expression.
    if any(el.label.casefold() in ("all clear", "ac") and el.enabled for el in view.elements):
        steps.insert(0, (("all clear", "ac"), "0"))
    elif _read_display(view) != "0":
        raise CalculatorError("Clear Calculator before starting; no input was sent.")

    previous = _read_display(view)
    for labels, expected in steps:
        fresh = read()
        if _read_display(fresh) != previous:
            raise CalculatorError("Calculator state changed before dispatch.")
        target = _button(fresh, *labels)
        check()
        action = screenact.accessibility_click(target, pid=pid, observer=observer,
                                               allow_background=True)
        if not action.ok:
            raise CalculatorError(action.error or "Calculator AXPress was refused.")
        dispatched(target.label)
        for attempt in range(5):
            after = read()
            if _read_display(after) == expected:
                if labels[0] != "equals" or any(
                    not el.protected and _normalized(el.value or el.name) in (
                        product.left + "×" + product.right,
                        "LastExpression:" + product.left + "×" + product.right,
                    ) for el in after.elements if el.role == "text"
                ):
                    break
            if attempt < 4:
                pause(0.075)
        else:
            raise CalculatorError("Calculator did not verify the expected expression state; no input was retried.")
        previous = expected
    return product.result
