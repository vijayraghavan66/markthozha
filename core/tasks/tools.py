"""core/tasks/tools.py — what a background agent may use.

An agent profile names the tools it wants; this decides what it gets. The
decision is made here, in code, rather than in the profile or a prompt,
because a background agent spends its time reading pages written by strangers
and nothing it reads may widen what it can do.

THE RULES
    Nothing that acts on the computer or on the world. No opening applications,
    typing, sending messages, moving files outside the task's own folder. A
    profile that names such a tool does not get it — the tool simply is not in
    this file. (Mark LVIII's approval policy is where acting tools will come
    back, behind a button a person presses.)

    The web and private memory are never in the same agent. An agent that can
    fetch a URL could be told by a page to put what it knows about the user
    into that URL. So an agent with web access is not given recall_memory, and
    its system prompt carries no stored facts.

    Files stay in the task's folder. Anything the user attached is copied into
    it at the start; reads and writes resolve inside it and refuse to leave.
"""
from __future__ import annotations

import time
from pathlib import Path

from core import outcome
from core.tasks.store import (append_private_text, ensure_private_dir,
                              secure_private_tree, write_private_text)

_WEB = {"web_search", "search_web", "fetch_page", "repo_research"}
KNOWN = ("search_web", "web_search", "fetch_page", "repo_research", "notes", "write_file", "file_processor",
         "verify_project",
         "recall_memory", "delegate_task", "delegation_status")
_MAX_WRITE = 2_000_000

_DECLS = {
    "search_web": {
        "name": "search_web",
        "description": ("Search the web and get a list of results — title, address and snippet — "
                        "to choose which pages to read with fetch_page. Try several phrasings, and "
                        "other languages where the topic is better covered. news=true for recent "
                        "news articles."),
        "parameters": {"type": "OBJECT", "properties": {
            "query": {"type": "STRING"},
            "max_results": {"type": "INTEGER", "description": "3-15, default 8"},
            "news": {"type": "BOOLEAN"}},
            "required": ["query"]},
    },
    "fetch_page": {
        "name": "fetch_page",
        "description": ("Read a web page or an online PDF in full — the page's own text, not a search "
                        "snippet. Use it on the most promising results before relying on them. "
                        "Public http(s) addresses only."),
        "parameters": {"type": "OBJECT", "properties": {
            "url": {"type": "STRING", "description": "the full address, starting with http"},
            "max_chars": {"type": "INTEGER", "description": "how much text to return, 2000-40000 "
                                                            "(default 15000)"}},
            "required": ["url"]},
    },
    "notes": {
        "name": "notes",
        "description": ("Your working notes for this task, kept on disk. add = record one finding, "
                        "with the URL it came from; read = get them all back. Long tasks trim old tool "
                        "results out of your memory to save space — your notes are never trimmed, so "
                        "note everything you will need for the final result."),
        "parameters": {"type": "OBJECT", "properties": {
            "action": {"type": "STRING", "enum": ["add", "read"]},
            "text": {"type": "STRING", "description": "for add: the finding and its source"}},
            "required": ["action"]},
    },
    "write_file": {
        "name": "write_file",
        "description": ("Save a file for the user in this task's folder — a table as CSV, a draft, "
                        "collected data. Returns where it was saved."),
        "parameters": {"type": "OBJECT", "properties": {
            "path": {"type": "STRING", "description": "a file name, e.g. comparison.csv"},
            "content": {"type": "STRING"}},
            "required": ["path", "content"]},
    },
    "recall_memory": {
        "name": "recall_memory",
        "description": "Look up a stored fact about the user. Empty query lists all.",
        "parameters": {"type": "OBJECT", "properties": {"query": {"type": "STRING"}}},
    },
    "delegate_task": {
        "name": "delegate_task",
        "description": ("Assign one independent, bounded subtask to a named specialist. The child "
                        "runs as a separate durable task with its own role, progress and result. "
                        "Only roles listed in the available role enum may be selected. Use this "
                        "for complex work that benefits from an independent contribution, not "
                        "simple questions. Child tasks cannot delegate again."),
        "parameters": {"type": "OBJECT", "properties": {
            "agent": {"type": "STRING"},
            "task": {"type": "STRING", "description": "A focused, self-contained subtask"},
            "files": {"type": "ARRAY", "items": {"type": "STRING"},
                      "description": "Optional relative input paths from this task's workspace"},
            "depends_on": {"type": "ARRAY", "items": {"type": "STRING"},
                            "description": "Earlier child task IDs that must finish successfully first"}},
            "required": ["agent", "task"]},
    },
    "delegation_status": {
        "name": "delegation_status",
        "description": ("Read actual status, recent events, result and copied artifacts for the "
                        "child tasks you delegated. Pass task_ids returned by delegate_task; "
                        "omit task_ids to inspect all children."),
        "parameters": {"type": "OBJECT", "properties": {
            "task_ids": {"type": "ARRAY", "items": {"type": "STRING"}}}},
    },
    "verify_project": {
        "name": "verify_project",
        "description": ("Run candidate-authored Python pytest or Node.js built-in tests from inputs/ in a "
                        "separate Codex workspace-only sandbox with network disabled; it can also run a "
                        "no-emit TypeScript compiler check. This proves only that the supplied tests or "
                        "compiler check ran, not that candidate tests cover the user's requested behavior. "
                        "No dependencies are installed. Reports actual exit status and source hash. "
                        "Use only after the coder child has finished and copied its candidate files."),
        "parameters": {"type": "OBJECT", "properties": {}, "required": []},
    },
}


def _inside(root: Path, rel: str) -> Path:
    root = root.resolve()
    given = Path(str(rel or ""))
    lexical = given if given.is_absolute() else root / given
    try:
        relative = lexical.absolute().relative_to(root)
        cursor = root
        for part in relative.parts:
            cursor = cursor / part
            if cursor.is_symlink():
                raise PermissionError("symbolic links are not allowed in task inputs")
    except ValueError:
        # The resolved containment check below gives the consistent escape error.
        pass
    target = lexical.resolve()
    if target != root and root not in target.parents:
        raise PermissionError("that path is outside this task's folder")
    return target


class TaskTools:
    def __init__(self, workdir: Path, wanted, log=print, *, delegate_roles=(),
                 delegate_fn=None, delegation_status_fn=None, cancel_event=None):
        self.workdir = Path(workdir)
        ensure_private_dir(self.workdir)
        secure_private_tree(self.workdir)
        self._log = log
        names = [n for n in dict.fromkeys(wanted) if n in KNOWN]
        self.delegate_roles = tuple(r for r in dict.fromkeys(delegate_roles)
                                    if isinstance(r, str) and r)
        self._delegate = delegate_fn
        self._delegation_status = delegation_status_fn
        self._cancel_event = cancel_event
        if not self._delegate:
            names = [n for n in names if n != "delegate_task"]
        if not self._delegation_status:
            names = [n for n in names if n != "delegation_status"]
        dropped = [n for n in wanted if n not in KNOWN]
        if dropped:
            log(f"[Tasks] not available to background agents: {', '.join(dropped)}")
        if _WEB & set(names) and "recall_memory" in names:
            names.remove("recall_memory")
        self.names = names
        self._borrowed: dict = {}
        # Called with (requested_url, document) for every page read in full —
        # the research runner keeps the text to check quotes against.
        self.on_page = None

    @property
    def has_web(self) -> bool:
        return bool(_WEB & set(self.names))

    def _action(self, name: str) -> dict:
        if name not in self._borrowed:
            import importlib
            tool = getattr(importlib.import_module(f"actions.{name}"), "TOOL", None)
            if not (isinstance(tool, dict) and callable(tool.get("handler"))):
                raise RuntimeError(f"actions/{name}.py has no usable TOOL")
            self._borrowed[name] = tool
        return self._borrowed[name]

    def declarations(self) -> list[dict]:
        out = []
        for name in self.names:
            if name in _DECLS:
                decl = dict(_DECLS[name])
                if name == "delegate_task":
                    if not self.delegate_roles:
                        continue
                    decl["parameters"] = dict(decl["parameters"])
                    decl["parameters"]["properties"] = dict(decl["parameters"]["properties"])
                    decl["parameters"]["properties"]["agent"] = {
                        "type": "STRING", "enum": list(self.delegate_roles)}
                out.append(decl)
                continue
            try:
                tool = self._action(name)
            except Exception as e:
                self._log(f"[Tasks] {name} unavailable: {e}")
                continue
            desc = tool["description"]
            if name == "file_processor":
                desc = ("Read, summarise or analyse a file in this task's folder. Files the user "
                        "attached are in inputs/. file_path is relative to the task's folder.")
            elif name == "web_search":
                desc = ("A quick synthesised answer from a search engine, with sources. Good for "
                        "orienting; for evidence, read the pages themselves with fetch_page. "
                        "mode: search | news | research | price | compare.")
            out.append({"name": name, "description": desc, "parameters": tool["parameters"]})
        return out

    def execute(self, name: str, args: dict) -> str:
        args = dict(args or {})
        if name not in self.names:
            return outcome.failed(name, "this tool is not available to this agent")
        try:
            if name == "fetch_page":
                return self._fetch(args)
            if name == "search_web":
                return self._search(args)
            if name == "notes":
                return self._notes(args)
            if name == "write_file":
                return self._write(args)
            if name == "recall_memory":
                from memory.memory_manager import search_memory
                return search_memory(str(args.get("query") or ""), limit=8)
            if name == "delegate_task":
                if not self._delegate:
                    return outcome.failed(name, "delegation is unavailable for this task")
                role = str(args.get("agent") or "").strip().lower()
                if role not in self.delegate_roles:
                    return outcome.failed(name, "that specialist role is not enabled for this task")
                subtask = " ".join(str(args.get("task") or "").split())
                if not subtask:
                    return outcome.failed(name, "task must describe a focused subtask")
                paths = args.get("files") or []
                if not isinstance(paths, list) or len(paths) > 3:
                    return outcome.failed(name, "files must contain at most three relative paths")
                copied = []
                for rel in paths:
                    try:
                        path = _inside(self.workdir, str(rel))
                    except PermissionError:
                        return outcome.failed(name, "an input path is outside this task's folder")
                    if not path.is_file() or path.is_symlink():
                        return outcome.failed(name, f"input is not a regular file: {rel}")
                    copied.append(str(path))
                dependencies = args.get("depends_on") or []
                if not isinstance(dependencies, list) or len(dependencies) > 3:
                    return outcome.failed(name, "depends_on must contain at most three child task IDs")
                return str(self._delegate(role, subtask, copied,
                                          str(args.get("_task_call_id") or ""), dependencies))
            if name == "delegation_status":
                if not self._delegation_status:
                    return outcome.failed(name, "delegation status is unavailable for this task")
                ids = args.get("task_ids") or []
                if not isinstance(ids, list) or len(ids) > 8:
                    return outcome.failed(name, "task_ids must contain at most eight child IDs")
                return str(self._delegation_status([str(i) for i in ids]))
            if name == "verify_project":
                candidate = self.workdir / "inputs"
                if candidate.is_symlink() or not candidate.is_dir():
                    return outcome.failed(name, "the verifier has no copied candidate under inputs/")
                names = [path.name for path in candidate.rglob("*") if path.is_file() and not path.is_symlink()]
                python_tests = any(n.startswith("test_") and n.endswith(".py")
                                   or n.endswith("_test.py") for n in names)
                node_tests = any(n.endswith((".js", ".mjs", ".cjs")) and
                                 (n.startswith("test_") or ".test." in n) for n in names)
                if python_tests:
                    profile = "python_pytest"
                elif node_tests:
                    profile = "node_test"
                elif "tsconfig.json" in names and any(n.endswith((".ts", ".tsx")) for n in names):
                    profile = "typescript_check"
                else:
                    return outcome.failed(name, "no supported Python/pytest, Node.js, or TypeScript check was found")
                from core.codex_verifier import verify_candidate
                from memory.config_manager import get_provider_config
                from providers.llm_codex_cli import configured_model
                model = configured_model(str(get_provider_config("codex_cli").get("model") or ""))
                verified = verify_candidate(
                    candidate, profile, approved=True, approved_root=self.workdir,
                    model=model, cancel_event=self._cancel_event,
                )
                details = {
                    "command": verified.command,
                    "exit_code": verified.exit_code,
                    "source_sha256": verified.source_sha256,
                    "elapsed_seconds": round(verified.elapsed_seconds, 2),
                    "files": verified.files,
                    "summary": verified.summary,
                    "tests_run": getattr(verified, "tests_run", 0),
                    "tests_passed": getattr(verified, "tests_passed", 0),
                    "test_origin": getattr(verified, "test_origin", "candidate"),
                }
                if not verified.passed:
                    return outcome.failed(name, verified.summary, **details)
                if profile in ("python_pytest", "node_test"):
                    return outcome.unverified(
                        name,
                        "candidate-authored tests passed, but no independent acceptance specification "
                        "established that they cover the requested behavior",
                        **details)
                if profile == "typescript_check":
                    return outcome.unverified(
                        name, "the TypeScript compiler check passed, but application behavior was not tested",
                        **details)
                return outcome.done(name, **details)
            from core.action_loader import _call_handler
            if name == "file_processor":
                if str(args.get("action") or "").lower() in ("run", "test"):
                    return outcome.failed(name, "running code is not available to background tasks")
                if not args.get("file_path"):
                    return outcome.failed(name, "file_path is required")
                args["file_path"] = str(_inside(self.workdir, args["file_path"]))
            result = str(_call_handler(self._action(name)["handler"], args, {}) or "Done.")
            if "<<<UNTRUSTED" not in result and name in ("file_processor", "web_search"):
                result = outcome.untrusted("file" if name == "file_processor" else "web", result)
            return result
        except Exception as e:
            return outcome.failed(name, f"{type(e).__name__}: {e}")

    # ── native tools ─────────────────────────────────────────────────────────
    def _fetch(self, args: dict) -> str:
        from core.tasks import web

        url = str(args.get("url") or "").strip()
        try:
            doc = web.fetch_document(url)
        except (web.Refused, web.FetchError) as e:
            return outcome.failed("fetch_page", str(e), url=url)
        if self.on_page is not None:
            try:
                self.on_page(url, doc)
            except Exception as e:
                self._log(f"[Tasks] page hook failed: {e}")
        return web.format_page(doc, args.get("max_chars") or 15_000)

    def _search(self, args: dict) -> str:
        from actions.web_search import _ddg_news, _ddg_search

        query = " ".join(str(args.get("query") or "").split())
        if not query:
            return outcome.failed("search_web", "search needs a query")
        try:
            n = max(3, min(15, int(args.get("max_results") or 8)))
        except (TypeError, ValueError):
            n = 8
        rows = _ddg_news(query, max_results=n) if args.get("news") else _ddg_search(query, max_results=n)
        rows = [r for r in rows or [] if r.get("url")]
        if not rows:
            return outcome.failed("search_web", "no results — try other words or another language",
                                  query=query)
        lines = [f"Results for: {query}"]
        for i, r in enumerate(rows, 1):
            lines.append(f"{i}. {r.get('title', '')}\n   {r['url']}\n   {(r.get('snippet') or '')[:300]}")
        return outcome.untrusted("web", "\n".join(lines))

    def _notes(self, args: dict) -> str:
        path = self.workdir / "notes.md"
        if str(args.get("action") or "read").lower() == "add":
            text = " ".join(str(args.get("text") or "").split())
            if not text:
                return outcome.failed("notes", "add needs the text of the note")
            append_private_text(path, f"- [{time.strftime('%H:%M')}] {text}\n")
            with path.open(encoding="utf-8") as fh:
                count = sum(1 for _ in fh)
            return outcome.done("notes", added=True, total_notes=count)
        if not path.exists():
            return "No notes yet."
        return path.read_text(encoding="utf-8")[-60_000:]

    def _write(self, args: dict) -> str:
        content = str(args.get("content") or "")
        if len(content.encode("utf-8")) > _MAX_WRITE:
            return outcome.failed("write_file", "that is larger than 2 MB")
        target = _inside(self.workdir / "files", str(args.get("path") or "").strip() or "output.txt")
        write_private_text(target, content)
        return outcome.done("write_file", saved=str(target), bytes=target.stat().st_size)
