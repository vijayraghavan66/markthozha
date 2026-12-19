#!/usr/bin/env python3
"""Collect Thozha local-reflex and model-action timing events from macOS Unified Logging.

Run only during an authorized manual Preview session. This collector does not
launch or control Thozha, inspect browser contents, or make network requests.
It records the matching log event and parsed latency summaries, never transcript
text. The app currently starts its observable clock at first transcription;
server VAD/end-of-speech timestamps are not available in this event stream.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

PAIR = re.compile(r"([A-Za-z]+→[A-Za-z]+)\s+n=(\d+)\s+p50=([\d.]+)ms\s+p95=([\d.]+)ms(?:\s+p99=([\d.]+)ms)?\s+max=([\d.]+)ms")
REFLEX = re.compile(r"thozha\.reflex\s+(\S+)\s+lang=(\S+)\s+status=(\S+)")
VOICE = re.compile(r"thozha\.voice_action\s+route=(\S+)\s+(?:action=(\S+)\s+)?status=(\S+)")
CANCEL_MS = re.compile(r"cancel_ms=([\d.]+)")
TURN_ID = re.compile(r"turn_id=([0-9A-Fa-f-]{8,40})")
EVENT_SEQ = re.compile(r"event_seq=(\d+)")
ACTION_SEQ = re.compile(r"action_seq=(\d+)")
STAGE_NS = re.compile(r"stage_ns=([^\s]+)")


def parse_event(obj: dict) -> dict | None:
    message = obj.get("eventMessage") or obj.get("message") or ""
    if "thozha.reflex" not in message and "thozha.voice_action" not in message:
        return None
    match = REFLEX.search(message)
    voice_match = VOICE.search(message)
    turn_id = TURN_ID.search(message)
    event_seq = EVENT_SEQ.search(message)
    action_seq = ACTION_SEQ.search(message)
    event = {
        "collected_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "collector_monotonic_ns": time.monotonic_ns(),
        "log_timestamp": obj.get("timestamp"),
        "process": obj.get("process"),
        "event": "local_reflex_completion" if match else "voice_action_telemetry",
        "latency_clock_origin": "first_transcript_fragment",
        "end_of_speech_measured": False,
        "latency_pairs": {},
    }
    if turn_id:
        event["turn_id"] = turn_id.group(1)
        if action_seq:
            event["action_id"] = f"{turn_id.group(1)}:{action_seq.group(1)}"
        if event_seq:
            event["correlation_id"] = f"{turn_id.group(1)}:{action_seq.group(1) if action_seq else '0'}:{event_seq.group(1)}"
    if stages := STAGE_NS.search(message):
        parsed_stages = {}
        for item in stages.group(1).split(","):
            name, sep, stamp = item.partition(":")
            if sep and stamp.isdigit():
                parsed_stages[name] = int(stamp)
        event["stage_monotonic_ns"] = parsed_stages
    if match:
        event.update({"action": match.group(1), "language": match.group(2), "status": match.group(3)})
    if voice_match:
        event.update({"route": voice_match.group(1), "action": voice_match.group(2), "status": voice_match.group(3)})
    if cancel_ms := CANCEL_MS.search(message):
        event["cancel_ms"] = float(cancel_ms.group(1))
    for m in PAIR.finditer(message):
        event["latency_pairs"][m.group(1)] = {
            "window_sample_count": int(m.group(2)), "p50_ms": float(m.group(3)),
            "p95_ms": float(m.group(4)), "p99_ms": float(m.group(5)) if m.group(5) else None,
            "max_ms": float(m.group(6)),
        }
    return event


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="JSONL destination; create it in a private local folder")
    parser.add_argument("--duration", type=float, default=0, help="stop after seconds (default: until Ctrl-C)")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("macOS Unified Logging is required")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    predicate = 'process == "Thozha Preview" AND (eventMessage CONTAINS "thozha.reflex" OR eventMessage CONTAINS "thozha.voice_action")'
    cmd = ["/usr/bin/log", "stream", "--style", "json", "--level", "info", "--predicate", predicate]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    start = dt.datetime.now().timestamp()
    count = 0
    timer = threading.Timer(args.duration, proc.terminate) if args.duration > 0 else None
    if timer:
        timer.daemon = True; timer.start()
    try:
        with args.output.open("a", encoding="utf-8") as out:
            for line in proc.stdout or ():
                if args.duration > 0 and dt.datetime.now().timestamp() - start >= args.duration:
                    break
                try:
                    obj = json.loads(line)
                except json.JSONDecodeError:
                    continue
                event = parse_event(obj)
                if event is None:
                    continue
                out.write(json.dumps(event, ensure_ascii=False, separators=(",", ":")) + "\n")
                out.flush()
                count += 1
    except KeyboardInterrupt:
        pass
    finally:
        if timer:
            timer.cancel()
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill(); proc.wait()
    print(f"Collected {count} voice/action timing events to {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
