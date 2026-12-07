# Local memory and conversation history

Mark keeps its existing editable long-term facts in `memory/long_term.json`.
The memory manager now exposes `edit_memory`, `export_memory_json`,
`import_memory_json`, and `clear_memory` for an owner-facing memory controller.
Imports are schema-versioned, size-bounded, limited to known fact categories,
and never follow paths from the import file.

Completed user and assistant transcript text is archived in
`memory/conversation_history.jsonl`. A conversation ID remains stable while the
Live socket reconnects and changes when a new app process starts. Audio,
screenshots, prompts, and tool arguments are not written to this archive.
Common API-token formats, labeled passwords/secrets, bearer tokens, and OTPs are
redacted before storage and before the text enters model context. Files are created with
owner-only permissions where the platform supports POSIX modes. Each message
is appended, flushed, and synced before the receive loop continues; this avoids
holding audio playback on the disk write. Labeled passwords, secrets, API keys,
bearer tokens, and OTPs are redacted from history and memory before storage or
model use. The archive is capped at 100 MB; when full, it preserves existing
rows and tells the owner to export or clear history rather than silently
deleting older conversations.

The `ConversationHistory` API can list/search conversations and turns, delete
one message or conversation, clear the archive, and export/import schema 1 JSON.
History imports are limited to 8 MiB and duplicate message IDs are ignored.
The archive is capped at 100 MB. At capacity, new turns are not saved and the
app asks the owner to export or clear history; it does not drop older rows.
The archive export format is `{"schema":1,"messages":[...]}`; each message
contains `id`, `conversation_id`, `timestamp`, `role`, `source`, and `text`.
Import rejects invalid rows and deduplicates by `id`. The memory export format
is `{"schema":1,"memory":{...}}`; it preserves supported fact categories and
the latest three session summaries. Imports can merge or replace and ignore
unrecognized categories. Export files use owner-only permissions where
supported and are written atomically. The native UI exposes fact editing,
memory import/export/clear, conversation search, per-conversation deletion,
and history import/export/clear. The `conversation_history` action can retrieve
matching old turns when the user asks to recall a past conversation; it returns
them as untrusted data rather than automatically adding all history to model
context. The `conversation_history` action provides explicit, user-triggered
search through old turns and wraps matched text as untrusted data.

Run the focused regression suite with:

```sh
PYTHONPATH=. python tools/test_memory_history.py
```
