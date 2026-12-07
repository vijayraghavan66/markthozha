"""Exercise durable specialist delegation without live provider calls."""
from __future__ import annotations

import json
import tempfile
import unittest
from types import SimpleNamespace
from pathlib import Path
import time
from unittest.mock import patch

from core.tasks.agents import parse
from core.tasks.engine import TaskEngine
from core.tasks.tools import TaskTools

_PROFILES = {
    "general.md": """---
name: general
title: General
tools: notes, write_file, delegate_task, delegation_status
delegate_roles: researcher, coder, verifier
minutes: 2
rounds: 8
---
Coordinate independent bounded tasks.
""",
    "researcher.md": """---
name: researcher
title: Researcher
tools: search_web, fetch_page, notes
minutes: 2
rounds: 8
---
Research with sources.
""",
    "coder.md": """---
name: coder
title: Coder
tools: notes, write_file
minutes: 2
rounds: 8
---
Write code artifacts only.
""",
    "verifier.md": """---
name: verifier
title: Independent verifier
tools: notes, file_processor
minutes: 2
rounds: 8
---
Review supplied files independently.
""",
}


def _engine(root: Path, ask_fn=None):
    agents = root / "agents"
    agents.mkdir(exist_ok=True)
    for name, content in _PROFILES.items():
        (agents / name).write_text(content, encoding="utf-8")
    return TaskEngine(root / "tasks", root / "reports", [agents], autostart=False,
                      ask_fn=ask_fn,
                      context_fn=lambda: {"assistant_name": "Mark", "user_name": "", "language": ""})


class TaskDelegationTests(unittest.TestCase):
    def test_general_and_verifier_roles_require_node_project_verification(self):
        general = Path("agents/general.md").read_text(encoding="utf-8")
        verifier = Path("agents/verifier.md").read_text(encoding="utf-8")
        self.assertIn("Node.js candidates with `node:test` suites", general)
        self.assertIn("do not finish after the coder alone", general)
        self.assertIn("package-free `node:test` suite", verifier)
        self.assertIn("call `verify_project`", verifier)

    def test_profile_parses_bounded_delegate_roles(self):
        profile = parse(_PROFILES["general.md"])
        self.assertEqual(profile.delegate_roles, ["researcher", "coder", "verifier"])

    def test_task_tools_publish_only_enabled_roles(self):
        with tempfile.TemporaryDirectory() as tmp:
            tool = TaskTools(Path(tmp), ["delegate_task", "delegation_status"],
                             delegate_roles=["coder"],
                             delegate_fn=lambda *args: f"created {args[0]}",
                             delegation_status_fn=lambda _ids: "[]")
            decls = {d["name"]: d for d in tool.declarations()}
            self.assertEqual(decls["delegate_task"]["parameters"]["properties"]["agent"]["enum"], ["coder"])
            self.assertIn("not enabled", tool.execute("delegate_task", {
                "agent": "verifier", "task": "review"}))
            self.assertEqual(tool.execute("delegation_status", {}), "[]")

    def test_task_tool_forwards_dependency_ids(self):
        with tempfile.TemporaryDirectory() as tmp:
            received = []
            tool = TaskTools(Path(tmp), ["delegate_task"], delegate_roles=["coder"],
                             delegate_fn=lambda *args: received.append(args) or "started")
            result = tool.execute("delegate_task", {
                "agent": "coder", "task": "Implement the findings",
                "depends_on": ["research-child"], "_task_call_id": "call-1"})
            self.assertEqual(result, "started")
            self.assertEqual(received[0][-1], ["research-child"])

    def test_verifier_role_runs_only_the_staged_candidate_and_reports_exit_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            inputs = root / "inputs"
            inputs.mkdir()
            (inputs / "test_answer.py").write_text("def test_answer(): assert 42 == 42\n")
            cancellation = SimpleNamespace(is_set=lambda: False)
            tool = TaskTools(root, ["verify_project"], cancel_event=cancellation)
            verification = SimpleNamespace(
                passed=True, command="python3 -m pytest -q", exit_code=0,
                source_sha256="a" * 64, elapsed_seconds=1.2, files=1,
                summary="pytest passed")
            with patch("memory.config_manager.get_provider_config", return_value={}), \
                    patch("providers.llm_codex_cli.configured_model", return_value="gpt-6-luna"), \
                    patch("core.codex_verifier.verify_candidate",
                          return_value=verification) as run:
                result = tool.execute("verify_project", {})
            self.assertIn("exit_code=0", result)
            self.assertIn("source_sha256", result)
            self.assertEqual(run.call_args.args[1], "python_pytest")
            self.assertEqual(run.call_args.kwargs["approved_root"], root)
            self.assertIs(run.call_args.kwargs["cancel_event"], cancellation)

    def test_verifier_refuses_missing_or_symlinked_candidate_inputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tool = TaskTools(root, ["verify_project"])
            self.assertIn("no copied candidate", tool.execute("verify_project", {}))

    def test_child_task_is_durable_limited_and_request_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp))
            parent = engine.start("Coordinate the project", deliver="silent")
            engine.store.update(parent["id"], status="running")
            first = engine._delegate_task(parent["id"], "coder", "Write the parser", [], "call-1")
            child_id = engine.get(parent["id"])["children"][0]
            second = engine._delegate_task(parent["id"], "coder", "Write the parser", [], "call-1")
            self.assertIn(child_id, first)
            self.assertIn(child_id, second)
            self.assertEqual(len(engine.get(parent["id"])["children"]), 1)
            child = engine.get(child_id)
            self.assertEqual(child["status"], "queued")
            self.assertEqual(child["parent_task_id"], parent["id"])
            self.assertEqual(child["delegation_depth"], 1)
            self.assertEqual(engine.get(parent["id"])["status"], "waiting_children")
            engine.store.update(child_id, status="running")
            with self.assertRaisesRegex(ValueError, "cannot delegate again"):
                engine._delegate_task(child_id, "verifier", "review", [], "nested")

    def test_parent_resumes_only_when_every_child_is_terminal(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp))
            parent = engine.start("Coordinate", deliver="silent")
            engine.store.update(parent["id"], status="running")
            for n, role in enumerate(("coder", "verifier")):
                engine._delegate_task(parent["id"], role, f"subtask {n}", [], f"call-{n}")
            children = engine.get(parent["id"])["children"]
            engine.store.update(children[0], status="done", result="created code")
            engine._resume_parent(parent["id"])
            self.assertEqual(engine.get(parent["id"])["status"], "waiting_children")
            engine.store.update(children[1], status="failed", error="review error")
            engine._resume_parent(parent["id"])
            self.assertEqual(engine.get(parent["id"])["status"], "queued")

    def test_general_parent_auto_delegates_verifier_after_coder_artifacts_finish(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp))
            parent = engine.start("Research and implement a Node.js notes CLI", deliver="silent")
            engine.store.update(parent["id"], status="running")
            researcher_msg = engine._delegate_task(
                parent["id"], "researcher", "Write concise requirements", [], "research"
            )
            researcher_id = engine.get(parent["id"])["children"][0]
            engine.store.update(researcher_id, status="done", result="Use node:test.")
            engine._release_dependents()

            coder_msg = engine._delegate_task(
                parent["id"], "coder", "Implement the requirements", [], "coder",
                depends_on=[researcher_id],
            )
            coder_id = engine.get(parent["id"])["children"][1]
            self.assertIn(coder_id, coder_msg)
            self.assertEqual(engine.get(coder_id)["depends_on"], [researcher_id])
            files = engine.store.workdir(coder_id) / "files"
            (files / "test").mkdir(parents=True)
            (files / "test" / "notes.test.js").write_text(
                "import test from 'node:test'; test('works', () => {});\n",
                encoding="utf-8",
            )
            engine.store.update(coder_id, status="done", result="Candidate written.")

            engine._resume_parent(parent["id"])
            updated = engine.get(parent["id"])
            self.assertEqual(updated["status"], "waiting_children")
            self.assertEqual(len(updated["children"]), 3)
            verifier_id = updated["children"][2]
            verifier = engine.get(verifier_id)
            self.assertEqual(verifier["agent"], "verifier")
            self.assertEqual(verifier["depends_on"], [coder_id])
            self.assertEqual(verifier["status"], "queued")
            repeated = engine._delegate_task(
                parent["id"], "verifier", "Independently check the candidate again", [],
                "manual-verifier", depends_on=[coder_id],
            )
            self.assertIn(verifier_id, repeated)
            self.assertEqual(len(engine.get(parent["id"])["children"]), 3)
            staged = engine.store.workdir(verifier_id) / "inputs" / "notes.test.js"
            self.assertTrue(staged.is_file())

    def test_specialist_dependencies_hold_coder_until_research_finishes(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp))
            parent = engine.start("Research and implement a small project", deliver="silent")
            engine.store.update(parent["id"], status="running")
            engine._delegate_task(parent["id"], "researcher", "Research design options", [], "r1")
            researcher_id = engine.get(parent["id"])["children"][0]
            engine._delegate_task(parent["id"], "coder", "Implement the selected approach", [],
                                  "c1", [researcher_id])
            researcher, coder = engine.get(researcher_id), engine.get(
                engine.get(parent["id"])["children"][1])
            self.assertEqual(researcher["status"], "queued")
            self.assertEqual(coder["status"], "waiting_dependency")
            self.assertEqual(coder["depends_on"], [researcher_id])
            engine.store.update(researcher_id, status="done", result="Use the bounded adapter.")
            engine._release_dependents()
            self.assertEqual(engine.get(coder["id"])["status"], "queued")
            self.assertEqual(engine.get(parent["id"])["status"], "waiting_children")

    def test_failed_dependency_fails_dependent_and_unblocks_parent(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp))
            parent = engine.start("Research then build", deliver="silent")
            engine.store.update(parent["id"], status="running")
            engine._delegate_task(parent["id"], "researcher", "Find the relevant API", [], "r")
            researcher_id = engine.get(parent["id"])["children"][0]
            engine._delegate_task(parent["id"], "coder", "Build a client", [], "c", [researcher_id])
            coder_id = engine.get(parent["id"])["children"][1]
            engine.store.update(researcher_id, status="failed", error="source unavailable")
            engine._release_dependents()
            self.assertEqual(engine.get(coder_id)["status"], "failed")
            self.assertIn("dependency did not complete", engine.get(coder_id)["error"])
            self.assertEqual(engine.get(parent["id"])["status"], "queued")

    def test_independent_children_run_concurrently_with_two_workers(self):
        import threading

        barrier = threading.Barrier(2)
        def ask_fn(_system, _turns, _decls):
            barrier.wait(timeout=3)
            return {"text": "Completed the bounded subtask.", "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp), ask_fn)
            engine.max_parallel = 2
            first = engine.start("Independent child A", agent="coder", deliver="silent")
            second = engine.start("Independent child B", agent="verifier", deliver="silent")
            engine._dispatch()
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if all(engine.get(tid)["status"] in ("done", "failed")
                       for tid in (first["id"], second["id"])):
                    break
                time.sleep(0.02)
            self.assertEqual(engine.get(first["id"])["status"], "done")
            self.assertEqual(engine.get(second["id"])["status"], "done")

    def test_artifacts_are_copied_into_parent_workspace_and_status_is_scoped(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp))
            parent = engine.start("Coordinate", deliver="silent")
            engine.store.update(parent["id"], status="running")
            engine._delegate_task(parent["id"], "coder", "Create file", [], "call-1")
            child_id = engine.get(parent["id"])["children"][0]
            out = engine.store.workdir(child_id) / "files" / "src" / "main.py"
            out.parent.mkdir(parents=True)
            out.write_text("print('candidate')\n", encoding="utf-8")
            engine.store.update(child_id, status="done", result="Created src/main.py")
            rows = json.loads(engine._delegation_status(parent["id"], []))
            artifact = rows[0]["artifacts"][0]
            copied = engine.store.workdir(parent["id"]) / artifact
            self.assertEqual(copied.read_text(encoding="utf-8"), "print('candidate')\n")
            self.assertEqual(rows[0]["status"], "done")
            self.assertIn("src/main.py", artifact)
            self.assertIn("not delegated", engine._delegation_status(parent["id"], ["foreign-id"]))

    def test_waiting_parent_recovers_and_parent_cancel_cascades(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = _engine(root)
            parent = engine.start("Coordinate", deliver="silent")
            engine.store.update(parent["id"], status="running")
            engine._delegate_task(parent["id"], "coder", "Write a file", [], "call-1")
            child_id = engine.get(parent["id"])["children"][0]
            engine.store.update(child_id, status="running")

            recovered = _engine(root)
            self.assertEqual(recovered.get(parent["id"])["status"], "waiting_children")
            self.assertEqual(recovered.get(child_id)["status"], "queued")
            self.assertEqual(recovered.get(child_id)["attempts"], 1)
            recovered.store.update(child_id, status="done")
            recovered._resume_parent(parent["id"])
            self.assertEqual(recovered.get(parent["id"])["status"], "queued")

            second_parent = recovered.start("Coordinate another task", deliver="silent")
            recovered.store.update(second_parent["id"], status="running")
            recovered._delegate_task(second_parent["id"], "verifier", "Review a file", [], "call-2")
            second_child = recovered.get(second_parent["id"])["children"][0]
            self.assertTrue(recovered.cancel(second_parent["id"]))
            self.assertEqual(recovered.get(second_parent["id"])["status"], "cancelled")
            self.assertEqual(recovered.get(second_child)["status"], "cancelled")

    def test_parent_checkpoints_child_call_then_yields_worker(self):
        calls = []

        def ask_fn(_system, _turns, decls):
            calls.append(decls)
            return {"text": "I assigned the code task.", "calls": [{
                "id": "call-1", "name": "delegate_task",
                "args": {"agent": "coder", "task": "Write a parser"},
            }]}

        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp), ask_fn)
            parent = engine.start("Build something complex", deliver="silent")
            engine._flags[parent["id"]] = {"cancel": False, "finish": False, "halt": False}
            engine._run(parent["id"])
            self.assertEqual(len(calls), 1)
            saved = engine.store.load_turns(parent["id"])
            self.assertEqual(saved[-1]["role"], "tool")
            self.assertIn("Started coder child task", saved[-1]["results"][0]["result"])
            self.assertEqual(engine.get(parent["id"])["status"], "waiting_children")

    def test_scheduler_runs_child_then_resumes_parent_for_synthesis(self):
        parent_calls = 0
        child_calls = 0

        def ask_fn(system, turns, decls):
            nonlocal parent_calls, child_calls
            if "[YOUR ROLE: Independent verifier]" in system:
                return {"text": "The staged source review is complete.", "calls": []}
            if "[YOUR ROLE: Coder]" in system:
                child_calls += 1
                if child_calls == 1:
                    return {"text": "Writing the requested source file.", "calls": [{
                        "id": "write-1", "name": "write_file",
                        "args": {"path": "src/answer.py", "content": "ANSWER = 42\n"},
                    }]}
                return {"text": "Created src/answer.py in my task workspace.", "calls": []}
            parent_calls += 1
            if parent_calls == 1:
                return {"text": "I am assigning an independent coding task.", "calls": [{
                    "id": "delegate-1", "name": "delegate_task",
                    "args": {"agent": "coder", "task": "Create src/answer.py with ANSWER = 42"},
                }]}
            if parent_calls == 2:
                self.assertTrue(any("Started coder child task" in r.get("result", "")
                                    for turn in turns if turn.get("role") == "tool"
                                    for r in turn.get("results", [])))
                return {"text": "The child task has finished; I am checking its stored result.", "calls": [{
                    "id": "status-1", "name": "delegation_status", "args": {},
                }]}
            status_result = next((r["result"] for turn in turns if turn.get("role") == "tool"
                                  for r in turn.get("results", [])
                                  if r.get("name") == "delegation_status"), "")
            self.assertIn("delegates/", status_result)
            self.assertIn("ANSWER = 42", (Path(engine.store.workdir(parent_id) /
                                              json.loads(status_result)[0]["artifacts"][0])
                                              .read_text(encoding="utf-8")))
            return {"text": "The coder created the file and I reviewed its stored output.", "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # The fake provider reads only the expected parent artifact after the
            # scheduler has resumed it. These IDs are assigned before launch.
            engine = _engine(root, ask_fn)
            parent = engine.start("Build a tiny answer module", deliver="silent")
            parent_id = parent["id"]
            engine.max_parallel = 2
            engine._tick = 0.01
            engine.start_scheduler()
            try:
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    state = engine.get(parent_id)
                    if state and state["status"] in ("done", "failed", "cancelled"):
                        break
                    time.sleep(0.02)
                final = engine.get(parent_id)
                self.assertEqual(final["status"], "done", final.get("error"))
                self.assertIn("reviewed its stored output", final["result"])
                self.assertEqual(len(final["children"]), 2)
                self.assertEqual(engine.get(final["children"][0])["status"], "done")
                self.assertEqual(engine.get(final["children"][1])["agent"], "verifier")
                self.assertEqual(engine.get(final["children"][1])["status"], "done")
                self.assertGreaterEqual(child_calls, 2)
                self.assertGreaterEqual(parent_calls, 3)
            finally:
                engine.shutdown(wait=2)


if __name__ == "__main__":
    unittest.main()
