import json
import re
import secrets
import unicodedata
from datetime import datetime
from threading import RLock
from pathlib import Path
import sys

from memory.private_io import (ensure_private_dir, ensure_private_file,
                               write_private_text)


def get_base_dir() -> Path:
    if getattr(sys, "frozen", False):
        return Path(sys.executable).parent
    return Path(__file__).resolve().parent.parent


BASE_DIR         = get_base_dir()
MEMORY_PATH      = BASE_DIR / "memory" / "long_term.json"
_lock            = RLock()
MAX_VALUE_LENGTH = 380
_SECRET_PATTERNS = (
    re.compile(r"\bAIza[0-9A-Za-z_-]{20,}\b"),
    re.compile(r"\bsk-[A-Za-z0-9_-]{20,}\b"),
    re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}\b"),
    re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b"),
    re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/-]{8,}={0,2}"),
    re.compile(
        r"(?i)\b(password|passwd|passcode|secret|api[ _-]?key|access[ _-]?token|"
        r"refresh[ _-]?token|auth[ _-]?token|token|otp|verification[ _-]?code|"
        r"one[ -]?time[ -]?(?:password|code))\b\s*(?:=|:|\bis\b)\s*"
        r"(?:\"[^\"]*\"|'[^']*'|[^\s,;]+)"
    ),
)
_SECRET_KEY = re.compile(
    r"(?i)(?:^|[ _-])(password|passwd|passcode|secret|api[ _-]?key|"
    r"access[ _-]?token|refresh[ _-]?token|auth[ _-]?token|token|otp|"
    r"verification[ _-]?code|one[ -]?time[ -]?(?:password|code))(?:$|[ _-])"
)


def _sanitize_tree(value, field: str = ""):
    if _SECRET_KEY.search(str(field or "")) and isinstance(value, str):
        return "[credential redacted]"
    if isinstance(value, str):
        for pattern in _SECRET_PATTERNS:
            value = pattern.sub("[credential redacted]", value)
        return value
    if isinstance(value, dict):
        if "value" in value and _SECRET_KEY.search(str(field or "")):
            clean = dict(value)
            clean["value"] = "[credential redacted]"
            return _sanitize_tree(clean)
        return {key: _sanitize_tree(item, str(key)) for key, item in value.items()}
    if isinstance(value, list):
        return [_sanitize_tree(item, field) for item in value]
    return value

# ── Why there are two very different numbers here ────────────────────────────
#
# There used to be one: MEMORY_MAX_CHARS = 2200, applied to the whole store. It
# was a *storage* limit, and it existed only because the entire memory was
# pasted into the system prompt on every connect — so growing the memory grew
# every single request. When it filled, _trim_to_limit() deleted the oldest
# entries and printed one line to a console nobody reads. A memory described as
# "deeply remembers projects, preferences and personal context" was in practice
# two pages long, and quietly forgot your sister's name after a few weeks.
#
# Storage and prompt budget are now separate concerns:
#
#   MEMORY_MAX_CHARS  — a runaway guard, not a feature limit. Nothing normal
#                       reaches it; a bug writing in a loop does.
#   PROMPT_CORE_CHARS — what actually rides in the system prompt every session.
#                       Smaller than the old whole-memory dump, so sessions
#                       start *faster* than before, not slower.
#
# Everything above the core stays on disk and is fetched on demand by the
# recall_memory tool — see search_memory() and format_memory_for_prompt().
MEMORY_MAX_CHARS  = 200_000
PROMPT_CORE_CHARS = 900
PROMPT_INDEX_CHARS = 420
# Most entries any one category may contribute to the core block, so a person
# with forty stored preferences still gets their sister into the prompt.
PROMPT_MAX_PER_CATEGORY = 6

def _empty_memory() -> dict:
    return {
        "identity":      {},
        "preferences":   {},
        "projects":      {},
        "relationships": {},
        "wishes":        {},
        "notes":         {},
    }

def load_memory() -> dict:
    ensure_private_dir(MEMORY_PATH.parent)
    if not MEMORY_PATH.exists():
        return _empty_memory()
    with _lock:
        try:
            ensure_private_file(MEMORY_PATH)
            data = json.loads(MEMORY_PATH.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                data = _sanitize_tree(data)
                base = _empty_memory()
                for key in base:
                    if key not in data:
                        data[key] = {}
                data.setdefault("_thozha_clear_generation", "")
                return data
            return _empty_memory()
        except Exception as e:
            print(f"[Memory] ⚠️ Load error: {e}")
            return _empty_memory()

def _all_entries(memory: dict) -> list[tuple]:
    entries = []
    for cat, items in memory.items():
        if not isinstance(items, dict):
            continue
        for key, entry in items.items():
            if isinstance(entry, dict) and "value" in entry:
                entries.append((cat, key, entry))
    return entries


# Set by main.py so a trim can reach the activity log. Deleting something a
# person told you and mentioning it only on stdout is how a memory loses trust.
_trim_notifier = None


def set_trim_notifier(fn) -> None:
    """Register a callable(str) that surfaces trims to the user."""
    global _trim_notifier
    _trim_notifier = fn


def _trim_to_limit(memory: dict) -> dict:
    if len(json.dumps(memory, ensure_ascii=False)) <= MEMORY_MAX_CHARS:
        return memory
    entries = _all_entries(memory)
    entries.sort(key=lambda t: t[2].get("updated", "0000-00-00"))
    dropped = []
    for cat, key, _ in entries:
        if len(json.dumps(memory, ensure_ascii=False)) <= MEMORY_MAX_CHARS:
            break
        del memory[cat][key]
        dropped.append(f"{cat}/{key}")
        print(f"[Memory] 🗑️  Trimmed {cat}/{key}")
    if dropped and _trim_notifier:
        try:
            _trim_notifier(
                f"SYS: Memory full — forgot {len(dropped)} oldest entries "
                f"({', '.join(dropped[:3])}{'…' if len(dropped) > 3 else ''})"
            )
        except Exception:
            pass
    return memory

def save_memory(memory: dict) -> None:
    if not isinstance(memory, dict):
        return
    memory = _sanitize_tree(memory)
    memory = _trim_to_limit(memory)
    with _lock:
        write_private_text(MEMORY_PATH, json.dumps(memory, indent=2, ensure_ascii=False))


def _truncate_value(val: str) -> str:
    if not isinstance(val, str):
        return str(val)
    val = _sanitize_tree(val)
    if len(val) > MAX_VALUE_LENGTH:
        return val[:MAX_VALUE_LENGTH].rstrip() + "…"
    return val


def _recursive_update(target: dict, updates: dict) -> bool:
    changed = False
    for key, value in updates.items():
        if value is None:
            continue
        if isinstance(value, str) and not value.strip():
            continue
        if isinstance(value, dict) and "value" not in value:
            if key not in target or not isinstance(target[key], dict):
                target[key] = {}
                changed = True
            if _recursive_update(target[key], value):
                changed = True
        else:
            raw_val = str(value["value"] if isinstance(value, dict) else value)
            new_val = ("[credential redacted]" if _SECRET_KEY.search(str(key))
                       else _truncate_value(raw_val))
            entry    = {"value": new_val, "updated": datetime.now().strftime("%Y-%m-%d")}
            existing = target.get(key, {})
            if not isinstance(existing, dict) or existing.get("value") != new_val:
                target[key] = entry
                changed = True
    return changed


def mutate_memory(mutator):
    """Apply a read-modify-write callback under the shared memory lock.

    The callback must be fast and local. Perform network or model work before
    calling it, then validate the current record inside the callback before
    applying any result based on an earlier snapshot.
    """
    if not callable(mutator):
        raise TypeError("memory mutator must be callable")
    with _lock:
        memory = load_memory()
        before = json.dumps(memory, ensure_ascii=False, sort_keys=True)
        result = mutator(memory)
        after = json.dumps(memory, ensure_ascii=False, sort_keys=True)
        if after != before:
            save_memory(memory)
        return result


def update_memory(memory_update: dict) -> dict:
    if not isinstance(memory_update, dict) or not memory_update:
        return load_memory()
    changed = False

    def apply(memory):
        nonlocal changed
        updates = dict(memory_update)
        # This is sync metadata owned by the host, never a model/user fact.
        updates.pop("_thozha_clear_generation", None)
        # Monitored topics are a replaceable collection (deleting a topic must
        # remove it), unlike ordinary fact categories which merge by key.
        monitors = updates.get("monitors")
        if isinstance(monitors, dict):
            updates.pop("monitors")
            if memory.get("monitors") != monitors:
                memory["monitors"] = monitors
                changed = True
        if updates and _recursive_update(memory, updates):
            changed = True
        return memory

    result = mutate_memory(apply)
    if changed:
        print(f"[Memory] 💾 Saved: {list(memory_update.keys())}")
    return result

def _entry_value(entry) -> str:
    """Accept both the {'value': ..., 'updated': ...} shape and a bare string,
    because early versions of the store wrote plain strings."""
    if isinstance(entry, dict):
        return str(entry.get("value", "") or "").strip()
    return str(entry or "").strip()


def _pretty(key: str) -> str:
    return key.replace("_", " ").strip()


# Identity is always in the prompt; these categories compete for the remaining
# budget by recency.
_CATEGORY_LABELS = {
    "preferences":   "Preferences",
    "projects":      "Active projects / goals",
    "relationships": "People in their life",
    "wishes":        "Wishes / plans",
    "notes":         "Notes",
}

_IDENTITY_FIELDS = ["name", "age", "birthday", "city", "job",
                    "language", "school", "nationality"]


def format_memory_for_prompt(memory: dict | None) -> str:
    """Build the memory block that goes into the system prompt.

    This used to dump everything. It now sends three things:

      1. IDENTITY  - always, in full. It is small, and it is wrong for the
         assistant to have to look up your name.
      2. RECENT    - the most recently updated entries from every other
         category, up to PROMPT_CORE_CHARS. Recency is the cheapest useful
         relevance signal available without embeddings.
      3. AN INDEX  - the *keys* of everything else, values omitted.

    Point 3 is what makes recall work at all. A model cannot decide to look
    something up if it does not know the thing exists: with only points 1 and 2,
    "who is Ayse?" would get "I don't know" while ayse_sister sat on disk
    unread. The index costs a few hundred characters and turns recall from a
    gamble into a lookup.

    Net effect on latency: this block is SMALLER than the old full dump, so
    every session connects with fewer tokens. Occasionally the model spends one
    extra round trip on recall_memory - covered by the acknowledgment it
    already speaks before any slow step."""
    if not memory:
        return ""

    core_lines: list[str] = []

    # 1. Identity - always, in full
    identity = memory.get("identity", {}) or {}
    for field in _IDENTITY_FIELDS:
        val = _entry_value(identity.get(field))
        if not val:
            continue
        if field == "language":
            # Labelled as an observation, not a setting. A bare "Language:
            # English" line written months ago reads like a standing order and
            # was one of the reasons a Turkish question came back in English.
            core_lines.append(
                f"Has spoken to you in: {val} (an observation about the past — "
                f"always answer in the language of their CURRENT message)")
        else:
            core_lines.append(f"{field.title()}: {val}")
    for key, entry in identity.items():
        if key in _IDENTITY_FIELDS:
            continue
        val = _entry_value(entry)
        if val:
            core_lines.append(f"{_pretty(key).title()}: {val}")

    # 2. Everything else, most recently updated first
    rest: list[tuple[str, str, str, str]] = []   # (updated, cat, key, value)
    for cat in _CATEGORY_LABELS:
        for key, entry in (memory.get(cat, {}) or {}).items():
            val = _entry_value(entry)
            if not val:
                continue
            updated = (entry.get("updated", "") if isinstance(entry, dict) else "") or "0000-00-00"
            rest.append((updated, cat, key, val))
    rest.sort(key=lambda t: t[0], reverse=True)

    used    = sum(len(l) + 1 for l in core_lines)
    shown: dict[str, list[str]] = {}
    overflow: dict[str, list[str]] = {}

    # Recency decides order, but no single category may take the whole budget.
    # Without the cap, someone with forty stored preferences gets a prompt that
    # is forty preferences and not one person's name — the categories that
    # matter most in conversation are also the ones that change least often, so
    # pure recency systematically buries them.
    per_cat_used: dict[str, int] = {}
    for _updated, cat, key, val in rest:
        line = f"  - {_pretty(key).title()}: {val}"
        if (per_cat_used.get(cat, 0) < PROMPT_MAX_PER_CATEGORY
                and used + len(line) + 1 <= PROMPT_CORE_CHARS):
            shown.setdefault(cat, []).append(line)
            per_cat_used[cat] = per_cat_used.get(cat, 0) + 1
            used += len(line) + 1
        else:
            overflow.setdefault(cat, []).append(_pretty(key))

    # The index is a table of contents, so it is interleaved across categories
    # rather than continuing in recency order. Sorted by recency it would list
    # twenty-four preferences before the first relationship, and the one entry
    # the index exists for — the old fact the model has no other way to know
    # about — would fall off the end.
    indexed: list[str] = []
    if overflow:
        cats  = [c for c in _CATEGORY_LABELS if overflow.get(c)]
        cursor = {c: 0 for c in cats}
        while cats:
            for cat in list(cats):
                i = cursor[cat]
                if i >= len(overflow[cat]):
                    cats.remove(cat)
                    continue
                indexed.append(overflow[cat][i])
                cursor[cat] = i + 1

    for cat, label in _CATEGORY_LABELS.items():
        if shown.get(cat):
            core_lines.append("")
            core_lines.append(f"{label}:")
            core_lines.extend(shown[cat])

    if not core_lines and not indexed:
        return ""

    out = [
        "[WHAT YOU KNOW ABOUT THIS PERSON — use naturally, never recite like a list]",
        *core_lines,
    ]

    # 3. The index of what is on disk but not in this prompt
    if indexed:
        budget, names = PROMPT_INDEX_CHARS, []
        for n in indexed:
            if budget - len(n) - 2 < 0:
                break
            names.append(n)
            budget -= len(n) + 2
        if names:
            out.append("")
            out.append(
                "[ALSO REMEMBERED — values not shown here. Call recall_memory "
                "with a keyword to read any of these before saying you do not know]"
            )
            out.append(", ".join(names)
                       + (f" (+{len(indexed) - len(names)} more)"
                          if len(indexed) > len(names) else ""))

    return "\n".join(out) + "\n"


# ── Recall ────────────────────────────────────────────────────────────────────

def _tokens(text: str) -> list[str]:
    """Unicode-aware word tokens for local, deterministic memory retrieval."""
    normalized = unicodedata.normalize("NFKC", str(text or "")).casefold()
    return [word for word in re.findall(r"\w+", normalized) if len(word) > 1]


def _score(query_words: list[str], cat: str, key: str, value: str) -> int:
    """Cheap lexical relevance. No embeddings, no network, no model call - this
    runs in well under a millisecond, which is the entire point: recall must
    cost one model round trip, never two."""
    key_words = set(_tokens(_pretty(key)))
    value_words = set(_tokens(value))
    category_words = set(_tokens(cat))
    score = 0
    for w in query_words:
        if not w:
            continue
        if w in key_words:
            score += 10
        elif any(len(w) >= 4 and (token.startswith(w) or w.startswith(token))
                 for token in key_words):
            # A conservative prefix match handles common inflections while
            # avoiding substring collisions such as "cat" matching "education".
            score += 4
        if w in value_words:
            score += 4
        if w in category_words:
            score += 1
    indexed_words = _tokens(f"{key} {value}")
    phrase_width = len(query_words)
    phrase_found = bool(phrase_width) and any(
        indexed_words[i:i + phrase_width] == query_words
        for i in range(max(0, len(indexed_words) - phrase_width + 1))
    )
    if phrase_found:
        score += 12
    return score


def search_memory(query: str, limit: int = 8) -> str:
    """Find stored facts matching `query`. Backs the recall_memory tool.

    An empty query is treated as "show me everything you know", capped - the
    model asks that when the user says "what do you remember about me?"."""
    memory = load_memory()
    words  = _tokens(query or "")

    rows: list[tuple[int, str, str, str, str]] = []
    for cat, items in memory.items():
        if not isinstance(items, dict):
            continue                     # skip 'sessions', which is a list
        for key, entry in items.items():
            val = _entry_value(entry)
            if not val:
                continue
            s = _score(words, cat, key, val) if words else 1
            if s > 0:
                updated = (entry.get("updated", "") if isinstance(entry, dict) else "") or ""
                rows.append((s, updated, cat, key, val))

    if not rows:
        return (f"Nothing stored about '{query}'." if query
                else "I have not stored anything about this person yet.")

    rows.sort(key=lambda r: (-r[0], r[1], r[3]))
    lines = [f"{cat}/{_pretty(key)}: {val}"
             for _s, _updated, cat, key, val in rows[:max(1, limit)]]
    head  = (f"Stored facts matching '{query}':" if query
             else "Everything currently stored:")
    more  = (f"\n(+{len(rows) - len(lines)} more — search with a narrower keyword)"
             if len(rows) > len(lines) else "")
    return head + "\n" + "\n".join(lines) + more


def all_entries_for_ui() -> list[dict]:
    """Flat list for the memory panel: what JARVIS knows, and when it learned it.
    Sorted newest first so the panel opens on what changed most recently."""
    memory = load_memory()
    rows = []
    for cat, items in memory.items():
        if not isinstance(items, dict):
            continue
        for key, entry in items.items():
            val = _entry_value(entry)
            if not val:
                continue
            rows.append({
                "category": cat,
                "key":      key,
                "value":    val,
                "updated":  (entry.get("updated", "") if isinstance(entry, dict) else ""),
            })
    rows.sort(key=lambda r: (r["updated"] or "0000-00-00"), reverse=True)
    return rows

def remember(key: str, value: str, category: str = "notes") -> str:
    valid = {"identity", "preferences", "projects", "relationships", "wishes", "notes"}
    if category not in valid:
        category = "notes"
    update_memory({category: {key: {"value": value}}})
    return f"Remembered: {category}/{key} = {value}"


def forget(key: str, category: str = "notes") -> str:
    with _lock:
        memory = load_memory()
        cat = memory.get(category, {})
        if key in cat:
            del cat[key]
            memory[category] = cat
            save_memory(memory)
            return f"Forgotten: {category}/{key}"
        return f"Not found: {category}/{key}"


forget_memory = forget


def forget_anywhere(key: str, category: str = "") -> str:
    """Forget `key` from `category`, or from whichever category holds it."""
    key = str(key or "").strip()
    if not key:
        return "Nothing to forget: no key given"
    if category:
        res = forget(key, category)
        if not res.startswith("Not found"):
            return res
    with _lock:
        memory = load_memory()
        for cat, entries in memory.items():
            if isinstance(entries, dict) and key in entries:
                return forget(key, cat)
    return f"Not found: {key}"


def edit_memory(key: str, value: str, category: str = "notes") -> str:
    """Owner-facing edit API; uses the same bounded, dated update path as remember."""
    valid = {"identity", "preferences", "projects", "relationships", "wishes", "notes"}
    key = str(key or "").strip()[:120]
    value = str(value or "").strip()
    if category not in valid:
        raise ValueError("unknown memory category")
    if not key or not value:
        raise ValueError("memory key and value are required")
    update_memory({category: {key: {"value": value}}})
    return f"Updated memory: {category}/{key}"


def export_memory_json(destination=None):
    """Export the local memory store as schema-versioned JSON or a private file."""
    payload = json.dumps({"schema": 1, "memory": load_memory()},
                         ensure_ascii=False, indent=2)
    if destination is None:
        return payload
    path = Path(destination)
    write_private_text(path, payload, private_parent=False)
    return path


def import_memory_json(payload, *, merge: bool = True) -> int:
    """Validate and import a memory export. No paths or arbitrary keys are read."""
    raw = payload.encode("utf-8") if isinstance(payload, str) else bytes(payload)
    if len(raw) > 2 * 1024 * 1024:
        raise ValueError("memory import exceeds the 2 MiB limit")
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError("memory import is not valid UTF-8 JSON") from exc
    if not isinstance(data, dict) or data.get("schema") != 1 or not isinstance(data.get("memory"), dict):
        raise ValueError("memory import must use schema 1 with a memory object")

    allowed = {"identity", "preferences", "projects", "relationships", "wishes", "notes"}
    incoming = data["memory"]
    validated = _empty_memory()
    for category, items in incoming.items():
        if category not in allowed:
            continue
        if not isinstance(items, dict):
            raise ValueError(f"memory category '{category}' must be an object")
        for key, entry in items.items():
            key = str(key).strip()[:120]
            if not key or not isinstance(entry, (str, dict)):
                continue
            value = entry.get("value", "") if isinstance(entry, dict) else entry
            if not isinstance(value, str) or not value.strip():
                continue
            validated[category][key] = {
                "value": _sanitize_tree(value.strip(), key) if _SECRET_KEY.search(key)
                         else _truncate_value(value.strip()),
                "updated": str(entry.get("updated", ""))[:10] if isinstance(entry, dict) else "",
            }

    imported_sessions = []
    sessions = incoming.get("sessions", [])
    if sessions is not None and not isinstance(sessions, list):
        raise ValueError("memory session summaries must be a list")
    for item in (sessions or [])[-_SESSION_MAX:]:
        if not isinstance(item, dict) or not isinstance(item.get("summary"), str):
            continue
        summary = _truncate_value(item["summary"].strip())[:280]
        if not summary:
            continue
        imported_sessions.append({
            "date": str(item.get("date", ""))[:10],
            "summary": summary,
            **({"language": str(item["language"])[:40]}
               if item.get("language") else {}),
        })

    with _lock:
        existing = load_memory()
        current = existing if merge else _empty_memory()
        if not merge:
            current["_thozha_clear_generation"] = memory_clear_token(existing)
        added = 0
        for category, items in validated.items():
            current.setdefault(category, {})
            for key, entry in items.items():
                if key not in current[category] or current[category][key] != entry:
                    current[category][key] = entry
                    added += 1
        if imported_sessions:
            previous = current.get("sessions", []) if merge else []
            if not isinstance(previous, list):
                previous = []
            for item in imported_sessions:
                if item not in previous:
                    previous.append(item)
                    added += 1
            current["sessions"] = previous[-_SESSION_MAX:]
        save_memory(current)
    return added


def clear_memory() -> int:
    """Clear saved facts and session summaries, retaining the same empty schema."""
    with _lock:
        memory = load_memory()
        count = sum(len(v) for k, v in memory.items() if isinstance(v, dict))
        count += len(memory.get("sessions", [])) if isinstance(memory.get("sessions"), list) else 0
        empty = _empty_memory()
        empty["_thozha_clear_generation"] = secrets.token_urlsafe(18)
        save_memory(empty)
        return count


def memory_clear_token(memory: dict | None = None) -> str:
    """Opaque owner-clear generation used to reject stale remote snapshots."""
    if memory is None:
        memory = load_memory()
    value = memory.get("_thozha_clear_generation", "") if isinstance(memory, dict) else ""
    return value if isinstance(value, str) else ""


# ── Session memory ─────────────────────────────────────────────────────────────

_SESSION_MAX = 3   # safety cap — in practice 0-1 entries after pop


def save_session_summary(summary: str, language: str = "") -> None:
    """Append a 1-2 sentence session summary to long_term.json['sessions']."""
    summary = _truncate_value((summary or "").strip())[:280]
    if not summary:
        return
    with _lock:
        memory = load_memory()
        sessions = memory.get("sessions", [])
        if not isinstance(sessions, list):
            sessions = []
        entry: dict = {
            "date": datetime.now().strftime("%Y-%m-%d"),
            "summary": summary[:280],
        }
        if language:
            entry["language"] = language
        sessions.append(entry)
        memory["sessions"] = sessions[-_SESSION_MAX:]
        save_memory(memory)
    print(f"[Memory] 📝 Session saved ({entry['date']}).")


def pop_last_session() -> dict | None:
    """
    Return AND remove the most recent session entry.
    Calling this consumes the entry so it is never repeated in future briefings.
    """
    with _lock:
        if not MEMORY_PATH.exists():
            return None
        try:
            memory = load_memory()
            sessions = memory.get("sessions", [])
            if not isinstance(sessions, list) or not sessions:
                return None
            entry = sessions.pop()
            memory["sessions"] = sessions
            save_memory(memory)
            # Summaries written before the identity fix name the assistant by
            # its inherited upstream name; never feed that back as fact.
            if isinstance(entry, dict) and isinstance(entry.get("summary"), str):
                import re as _re
                try:
                    from core.identity import assistant_name as _an
                    _name = _an()
                except Exception:
                    _name = "Thozha"
                entry["summary"] = _re.sub(r"(?i)\bj\.?a\.?r\.?v\.?i\.?s\b", _name, entry["summary"])
            return entry
        except Exception as e:
            print(f"[Memory] ⚠️ pop_last_session error ({type(e).__name__}).")
            return None
