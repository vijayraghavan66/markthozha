"""
BackgroundMonitor — user-configured topic watching.
Checks DDG news once per day per topic; alerts JARVIS when a new headline appears.
No crypto, no finance, no uninvited tracking.
"""
import hashlib
import re
import secrets
from datetime import datetime
from pathlib import Path


# ── Blocked categories (never monitor regardless of what user says) ────────────

_BLOCKED = {
    # Brand / asset names — spelled the same in every language
    "bitcoin", "ethereum", "dogecoin", "solana", "binance",
    "nft", "blockchain", "defi", "altcoin", "memecoin", "coin", "token",
    # spellings of the "crypto" root across different languages
    "crypto", "kripto", "cripto", "krypto", "крипто", "仮想通貨", "暗号資産",
    "cryptocurrency",
}

def _is_blocked(topic: str) -> bool:
    t = topic.lower()
    return any(word in t for word in _BLOCKED)


# ── Slug / hash helpers ────────────────────────────────────────────────────────

def _slug(topic: str) -> str:
    return re.sub(r"[^a-z0-9]+", "_", topic.lower().strip())[:40].strip("_")

def _title_hash(title: str) -> str:
    return hashlib.md5(title.encode("utf-8", errors="ignore")).hexdigest()[:12]


# ── Memory I/O ─────────────────────────────────────────────────────────────────

def _load() -> dict:
    from memory.memory_manager import load_memory
    data = load_memory().get("monitors", {})
    return data if isinstance(data, dict) else {}

def _save(monitors: dict) -> None:
    from memory.memory_manager import update_memory
    update_memory({"monitors": monitors})


# ── Public API ─────────────────────────────────────────────────────────────────

def add_monitor(topic: str) -> str:
    topic = topic.strip()
    if not topic:
        return "Please specify a topic to monitor."
    if _is_blocked(topic):
        return "I don't monitor crypto or financial topics."
    slug = _slug(topic)
    from memory.memory_manager import mutate_memory

    def add(memory):
        monitors = memory.get("monitors")
        if not isinstance(monitors, dict):
            monitors = {}
            memory["monitors"] = monitors
        if slug in monitors:
            current = monitors[slug]
            label = current.get("topic", topic) if isinstance(current, dict) else topic
            return f"Already monitoring: {label}"
        monitors[slug] = {
            "topic": topic,
            "added": datetime.now().strftime("%Y-%m-%d"),
            "last_check": "",
            "last_hash": "",
            "_generation": secrets.token_hex(8),
        }
        return f"Now monitoring: {topic}"

    result = mutate_memory(add)
    if result.startswith("Now monitoring:"):
        print("[Monitor] ➕ Added a topic to the watch list.")
    return result


def remove_monitor(topic: str) -> str:
    topic = topic.strip().lower()
    if not topic:
        return "Please specify a topic to stop monitoring."
    slug = _slug(topic)
    from memory.memory_manager import mutate_memory

    def remove(memory):
        monitors = memory.get("monitors")
        if not isinstance(monitors, dict):
            return None
        key = slug if slug in monitors else next(
            (key for key, value in monitors.items() if isinstance(value, dict)
             if topic in str(value.get("topic", "")).lower()), None)
        if key is None:
            return None
        value = monitors.pop(key)
        return value.get("topic", key) if isinstance(value, dict) else key

    label = mutate_memory(remove)
    return f"Stopped monitoring: {label}" if label else f"Not found in monitored topics: {topic}"


def list_monitors() -> list[str]:
    return [v.get("topic", k) if isinstance(v, dict) else k
            for k, v in _load().items()]


def check_all() -> list[str]:
    """
    Run all pending topic checks (once per day per topic).
    Returns a list of [MONITOR_ALERT] strings — empty if nothing new.
    """
    from actions.web_search import _ddg_news

    monitors = _load()
    if not monitors:
        return []

    today   = datetime.now().strftime("%Y-%m-%d")
    staged = {}
    alert_candidates = {}

    for slug, data in monitors.items():
        if not isinstance(data, dict):
            continue
        if data.get("last_check") == today:
            continue                     # already checked today

        topic = data.get("topic", slug)
        try:
            results = _ddg_news(topic, max_results=5)
            if not results:
                staged[slug] = (dict(data), {"last_check": today})
                continue

            top   = results[0]
            title = top.get("title", "").strip()
            if not title:
                continue

            h = _title_hash(title)
            updates = {"last_check": today, "last_hash": h}
            if h == data.get("last_hash"):
                staged[slug] = (dict(data), updates)
                continue                 # same headline as last check — no alert
            staged[slug] = (dict(data), updates)

            snippet = top.get("snippet", "")[:150]
            source  = top.get("source", "")
            parts   = [f"[MONITOR_ALERT] {topic}", f"Headline: {title}"]
            if snippet:
                parts.append(snippet)
            if source:
                parts.append(f"Source: {source}")
            alert_candidates[slug] = "\n".join(parts)

        except Exception as e:
            print(f"[Monitor] ⚠️ Topic check failed ({type(e).__name__}); details redacted.")

    if not staged:
        return []

    from memory.memory_manager import mutate_memory

    def apply_check_results(memory):
        current = memory.get("monitors")
        if not isinstance(current, dict):
            return {}
        applied = {}
        for slug, (snapshot, updates) in staged.items():
            row = current.get(slug)
            if not isinstance(row, dict):
                continue
            generation = snapshot.get("_generation")
            if generation:
                if (row.get("_generation") != generation
                        or row.get("last_check") != snapshot.get("last_check")
                        or row.get("last_hash") != snapshot.get("last_hash")):
                    continue
            elif row != snapshot:
                # Older rows have no generation. Apply only while the complete
                # record still matches the snapshot checked over the network.
                continue
            row.update(updates)
            applied[slug] = dict(row)
        return applied

    applied = mutate_memory(apply_check_results)
    current = _load()
    alerts = []
    for slug, text in alert_candidates.items():
        row = current.get(slug)
        if isinstance(row, dict) and row == applied.get(slug):
            alerts.append(text)

    return alerts
