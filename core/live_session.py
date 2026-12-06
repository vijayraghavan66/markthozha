"""Small policy helpers for keeping Gemini Live sessions continuous."""
from __future__ import annotations

import math


def contains_assistant_output(response) -> bool:
    """Whether a Live frame contains model output rather than inbound audio text.

    Input-transcription and session-metadata frames prove the socket is alive,
    but they do not prove the assistant answered the user's turn. The voice
    watchdog must stay armed through those frames.
    """
    if getattr(response, "data", None):
        return True
    content = getattr(response, "server_content", None)
    output = getattr(content, "output_transcription", None) if content is not None else None
    if str(getattr(output, "text", "") or "").strip():
        return True
    tool_call = getattr(response, "tool_call", None)
    calls = getattr(tool_call, "function_calls", None) if tool_call is not None else None
    return bool(calls)


def goaway_wait_seconds(message, *, default: float = 20.0,
                        maximum: float = 600.0) -> float:
    """Return the bounded delay before reconnecting on a Live GoAway message.

    The SDK currently exposes ``time_left`` as a duration, but accepting a
    numeric value and protobuf-style ``seconds``/``nanos`` keeps this boundary
    tolerant of generated SDK representations. A few seconds of server time
    are kept by the caller for the reconnect handshake.
    """
    value = getattr(message, "time_left", None)
    if value is None and isinstance(message, dict):
        value = message.get("time_left")
    if value is None:
        return max(0.0, min(float(maximum), float(default)))
    try:
        seconds = float(value.total_seconds())
    except Exception:
        try:
            seconds = float(value)
        except (TypeError, ValueError):
            try:
                seconds = float(getattr(value, "seconds", 0)) + float(
                    getattr(value, "nanos", 0)) / 1_000_000_000
            except (TypeError, ValueError):
                seconds = float(default)
    if not math.isfinite(seconds):
        seconds = float(default)
    return max(0.0, min(float(maximum), seconds))
