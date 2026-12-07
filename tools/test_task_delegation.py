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
Coordinate independent bounded tasks. delegation_status is declared and available to you.
Never claim this tool is missing or unavailable. Use the current child snapshot if a tool call
cannot be made; synthesize from durable child results and artifacts after restart.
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
tools: notes, file_processor, verify_project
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
    def test_secret_like_tool_argument_is_absent_from_task_json_and_event_feed(self):
        secret = "PRIVATE_QUERY_SENTINEL_DO_NOT_PERSIST"
        calls = 0

        def ask_fn(_system, _turns, _decls):
            nonlocal calls
            calls += 1
            if calls == 1:
                return {"text": "Saving the artifact.", "calls": [{
                    "id": "private-arg", "name": "write_file",
                    "args": {"path": "output.txt", "content": secret},
                }]}
            return {"text": "Saved the requested artifact.", "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp), ask_fn)
            task = engine.start("Save a short artifact", agent="coder", deliver="silent")
            engine._flags[task["id"]] = {"cancel": False, "finish": False, "halt": False}
            engine._run(task["id"])
            persisted = engine.store._path(task["id"]).read_text(encoding="utf-8")
            feed = json.dumps(engine.events_since({}).get("events", []), ensure_ascii=False)
            self.assertNotIn(secret, persisted)
            self.assertNotIn(secret, feed)
            self.assertIn("write_file (2 parameters)", persisted)
            self.assertIn("write_file (2 parameters)", feed)

    def test_general_and_verifier_roles_require_node_project_verification(self):
        general = Path("agents/general.md").read_text(encoding="utf-8")
        verifier = Path("agents/verifier.md").read_text(encoding="utf-8")
        coder = Path("agents/coder.md").read_text(encoding="utf-8")
        self.assertIn("Node.js candidates with `node:test` suites", general)
        self.assertIn("do not finish after the coder alone", general)
        self.assertIn("delegation_status` is declared and available", general)
        general = " ".join(general.split())
        self.assertIn("Never claim that this tool is missing or unavailable", general)
        self.assertIn("included in your task context every round", general)
        self.assertIn("package-free `node:test` suite", verifier)
        self.assertIn("call `verify_project`", verifier)
        self.assertIn("incomplete until at least one non-empty file", coder)
        self.assertIn("under files/ with write_file", coder)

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

    def test_verifier_runs_staged_candidate_tests_but_does_not_claim_behavior_verified(self):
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
            self.assertIn("status=unverified action=verify_project", result)
            self.assertIn("exit_code=0", result)
            self.assertIn("source_sha256", result)
            self.assertIn("candidate-authored tests passed", result)
            self.assertIn("test_origin=candidate", result)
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
            staged = engine.store.workdir(verifier_id) / "inputs" / "test" / "notes.test.js"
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
        coder_rounds = 0
        guard = threading.Lock()
        def ask_fn(system, _turns, _decls):
            nonlocal coder_rounds
            if "[YOUR ROLE: Coder]" in system:
                with guard:
                    coder_rounds += 1
                    first = coder_rounds == 1
                if first:
                    barrier.wait(timeout=3)
                    return {"text": "Saving the test artifact.", "calls": [{
                        "id": "write-concurrent", "name": "write_file",
                        "args": {"path": "src/concurrent.py", "content": "VALUE = 1\n"},
                    }]}
            else:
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

    def test_running_task_cancellation_stops_before_the_pending_tool(self):
        import threading
        entered, release = threading.Event(), threading.Event()
        def ask_fn(_system, _turns, _decls):
            entered.set()
            self.assertTrue(release.wait(3))
            return {"text": "The model proposed a file write.", "calls": [{
                "id": "write-after-cancel", "name": "write_file",
                "args": {"path": "must_not_exist.txt", "content": "cancelled"},
            }]}

        with tempfile.TemporaryDirectory() as tmp:
            engine = _engine(Path(tmp), ask_fn)
            engine._tick = 0.01
            task = engine.start("Wait for cancellation", deliver="silent")
            engine.start_scheduler()
            try:
                self.assertTrue(entered.wait(3))
                self.assertTrue(engine.cancel(task["id"]))
                release.set()
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline and engine.get(task["id"])["status"] not in (
                        "cancelled", "failed", "done"):
                    time.sleep(0.01)
                final = engine.get(task["id"])
                self.assertEqual(final["status"], "cancelled")
                self.assertFalse((engine.store.workdir(task["id"]) / "files" /
                                  "must_not_exist.txt").exists())
            finally:
                release.set()
                engine.shutdown(wait=2)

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

    def test_artifact_handoff_refuses_symlinked_source_and_destination(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = _engine(root)
            parent = engine.start("Coordinate", deliver="silent")
            engine.store.update(parent["id"], status="running")
            engine._delegate_task(parent["id"], "coder", "Create file", [], "call-1")
            child_id = engine.get(parent["id"])["children"][0]
            child_root = engine.store.workdir(child_id)
            child_root.mkdir(parents=True, exist_ok=True)
            external = root / "outside"
            external.mkdir()
            (external / "secret.txt").write_text("outside", encoding="utf-8")
            try:
                (child_root / "files").symlink_to(external, target_is_directory=True)
            except (OSError, NotImplementedError):
                self.skipTest("symlink creation is unavailable on this platform")
            self.assertEqual(engine._collect_child_artifacts(parent["id"], child_id), [])

            (child_root / "files").unlink()
            files = child_root / "files"
            files.mkdir()
            (files / "candidate.txt").write_text("candidate", encoding="utf-8")
            parent_root = engine.store.workdir(parent["id"])
            parent_root.mkdir(parents=True, exist_ok=True)
            (parent_root / "delegates").symlink_to(external, target_is_directory=True)
            self.assertEqual(engine._collect_child_artifacts(parent["id"], child_id), [])
            self.assertEqual((external / "secret.txt").read_text(encoding="utf-8"), "outside")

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

    def test_restart_reconciles_completed_coder_by_queuing_missing_verifier(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            first = _engine(root)
            parent = first.start("Build and verify a Python project", deliver="silent")
            first.store.update(parent["id"], status="running")
            first._delegate_task(parent["id"], "coder", "Create a pytest candidate", [], "coder")
            coder_id = first.get(parent["id"])["children"][0]
            candidate = first.store.workdir(coder_id) / "files" / "test_answer.py"
            candidate.parent.mkdir(parents=True, exist_ok=True)
            candidate.write_text("def test_answer(): assert 42 == 42\n", encoding="utf-8")
            first.store.update(coder_id, status="done", result="Candidate written.")

            # Simulate power loss between the coder's terminal checkpoint and
            # `_finish()`'s normal parent-resume callback.
            recovered = _engine(root)
            task = recovered.get(parent["id"])
            self.assertEqual(task["status"], "waiting_children")
            self.assertEqual(len(task["children"]), 2)
            verifier = recovered.get(task["children"][1])
            self.assertEqual(verifier["agent"], "verifier")
            self.assertEqual(verifier["depends_on"], [coder_id])
            self.assertEqual(verifier["status"], "queued")
            self.assertTrue((recovered.store.workdir(verifier["id"]) / "inputs" /
                             "test_answer.py").is_file())

    def test_restarted_parent_synthesizes_from_untrusted_child_snapshot(self):
        expected_hash = "c" * 64
        parent_id = ""
        model_calls = []

        def ask_fn(system, turns, declarations):
            model_calls.append(declarations)
            self.assertIn("[YOUR ROLE: General]", system)
            self.assertIn("delegation_status", {item["name"] for item in declarations})
            snapshots = [turn["text"] for turn in turns
                         if turn.get("role") == "user"
                         and str(turn.get("text") or "").startswith("[CURRENT DELEGATION SNAPSHOT]")]
            self.assertEqual(len(snapshots), 1)
            snapshot = snapshots[0]
            self.assertIn("<<<UNTRUSTED source=delegated-task-snapshot>>>", snapshot)
            self.assertIn("source_sha256=" + expected_hash, snapshot)
            self.assertIn("tests/answer.test.js", snapshot)
            self.assertIn("Researcher found the required Node.js behavior", snapshot)
            self.assertIn("Candidate-authored tests passed", snapshot)
            self.assertIn("never claim this tool is missing or unavailable", system.lower())
            # Intentionally synthesize directly from persisted context. This
            # parent round makes no delegation_status call.
            return {"text": "The research and implementation are complete. Candidate-authored tests passed, "
                            "but requested behavior remains unverified without independent acceptance criteria.",
                    "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            first = _engine(root)
            parent = first.start("Research, implement and verify a Node.js feature", deliver="silent")
            parent_id = parent["id"]
            first.store.update(parent_id, status="running")
            first._delegate_task(parent_id, "researcher", "Research expected behavior", [], "research")
            researcher_id = first.get(parent_id)["children"][0]
            first.store.update(researcher_id, status="done",
                               result="Researcher found the required Node.js behavior.")
            first._delegate_task(parent_id, "coder", "Implement the Node.js feature", [], "coder",
                                 depends_on=[researcher_id])
            coder_id = first.get(parent_id)["children"][1]
            artifact = first.store.workdir(coder_id) / "files" / "tests" / "answer.test.js"
            artifact.parent.mkdir(parents=True)
            artifact.write_text("import test from 'node:test';\n", encoding="utf-8")
            first.store.update(coder_id, status="done", result="Implemented the feature.")
            first._delegate_task(parent_id, "verifier", "Verify the test suite", [], "verifier",
                                 depends_on=[coder_id])
            verifier_id = first.get(parent_id)["children"][2]
            first.store.save_turns(verifier_id, [{"role": "tool", "results": [{
                "id": "verify-1", "name": "verify_project",
                "result": ("status=unverified action=verify_project command='node --test' "
                           "reason='candidate tests do not establish requested behavior' "
                           f"exit_code=0 source_sha256={expected_hash}"),
            }]}])
            first.store.update(verifier_id, status="done",
                               result="Candidate-authored tests passed; requested behavior remains unverified.")

            # Recovery must preserve the three terminal children and synthesize
            # from the fresh persisted snapshot, even when the model skips a
            # status tool call entirely.
            recovered = _engine(root, ask_fn)
            self.assertEqual(recovered.get(parent_id)["status"], "queued")
            recovered._flags[parent_id] = {"cancel": False, "finish": False, "halt": False}
            recovered._run(parent_id)
            final = recovered.get(parent_id)
            self.assertEqual(final["status"], "done", final.get("error"))
            self.assertIn("requested behavior remains unverified", final["result"])
            self.assertEqual(len(model_calls), 1)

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

    def test_contextual_followup_is_injected_into_the_next_model_round(self):
        parent_id = ""
        rounds = 0

        def ask_fn(_system, turns, _decls):
            nonlocal rounds
            rounds += 1
            if rounds == 1:
                self.assertTrue(engine.steer(parent_id, "Include one short usage example."))
                return {"text": "I am recording the initial note.", "calls": [{
                    "id": "note-1", "name": "notes",
                    "args": {"action": "add", "text": "Initial outline started."},
                }]}
            updates = [turn.get("text", "") for turn in turns
                       if turn.get("role") == "user" and "[UPDATE FROM THE USER" in turn.get("text", "")]
            self.assertEqual(len(updates), 1)
            self.assertIn("Include one short usage example.", updates[0])
            return {"text": "Completed the outline with the requested usage example.", "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = _engine(root, ask_fn)
            parent = engine.start("Prepare an outline", deliver="silent")
            parent_id = parent["id"]
            engine._flags[parent_id] = {"cancel": False, "finish": False, "halt": False}
            engine._run(parent_id)
            final = engine.get(parent_id)
            self.assertEqual(final["status"], "done")
            self.assertEqual(rounds, 2)
            self.assertIn("usage example", final["result"])
            self.assertEqual(final["notes_in"], [])

    def test_coder_text_only_completion_gets_one_write_file_retry(self):
        parent_id = ""
        calls = 0

        def ask_fn(_system, turns, declarations):
            nonlocal calls
            calls += 1
            if calls == 1:
                return {"text": "I completed the implementation.", "calls": []}
            task = engine.get(parent_id)
            self.assertEqual(task["coder_artifact_retry_count"], 1)
            if calls == 2:
                self.assertTrue(task["coder_artifact_retry_pending"])
                self.assertEqual([item["name"] for item in declarations], ["write_file"])
                self.assertTrue(any("[CODER OUTPUT CHECK]" in turn.get("text", "")
                                    for turn in turns))
                return {"text": "Saving the requested module now.", "calls": [{
                    "id": "write-module", "name": "write_file",
                    "args": {"path": "src/module.py", "content": "VALUE = 42\n"},
                }]}
            self.assertTrue((engine.store.workdir(parent_id) / "files" /
                             "src" / "module.py").is_file())
            self.assertTrue(declarations)
            return {"text": "The module was saved to src/module.py.", "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = _engine(root, ask_fn)
            task = engine.start("Create a module", agent="coder", deliver="silent")
            parent_id = task["id"]
            engine._flags[parent_id] = {"cancel": False, "finish": False, "halt": False}
            engine._run(parent_id)
            final = engine.get(parent_id)
            self.assertEqual(final["status"], "done", final.get("error"))
            self.assertEqual(final["coder_artifact_retry_count"], 1)
            self.assertFalse(final["coder_artifact_retry_pending"])
            self.assertEqual(calls, 3)
            self.assertIn("files/src/module.py", Path(final["report"]).read_text(encoding="utf-8"))

    def test_interrupted_coder_recovery_is_resumed_after_restart(self):
        task_id = ""
        first_calls = 0
        engine = None

        class HaltBeforeDispatch(dict):
            call_reads = 0

            def get(self, key, default=None):
                if key == "calls":
                    self.call_reads += 1
                    if self.call_reads == 2:
                        engine._flags[task_id]["halt"] = True
                return super().get(key, default)

        def first_ask(_system, _turns, _declarations):
            nonlocal first_calls
            first_calls += 1
            if first_calls == 1:
                return {"text": "I finished the code.", "calls": []}
            return HaltBeforeDispatch({"text": "Writing the missing file.", "calls": [{
                "id": "write-after-restart", "name": "write_file",
                "args": {"path": "src/recovered.py", "content": "VALUE = 1\n"},
            }]})

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = _engine(root, first_ask)
            task = engine.start("Create a file", agent="coder", deliver="silent")
            task_id = task["id"]
            engine._flags[task_id] = {"cancel": False, "finish": False, "halt": False}
            engine._run(task_id)
            interrupted = engine.get(task_id)
            self.assertEqual(interrupted["status"], "running")
            self.assertEqual(interrupted["coder_artifact_retry_count"], 1)
            self.assertTrue(interrupted["coder_artifact_retry_pending"])
            self.assertFalse((engine.store.workdir(task_id) / "files").exists())

            def resumed_ask(_system, _turns, declarations):
                if not (engine.store.workdir(task_id) / "files" / "src" / "recovered.py").exists():
                    self.assertEqual([item["name"] for item in declarations], ["write_file"])
                    self.assertTrue(restarted.get(task_id)["coder_artifact_retry_pending"])
                    return {"text": "Saving the file.", "calls": [{
                        "id": "write-recovered", "name": "write_file",
                        "args": {"path": "src/recovered.py", "content": "VALUE = 1\n"},
                    }]}
                return {"text": "The file was saved.", "calls": []}

            restarted = _engine(root, resumed_ask)
            self.assertEqual(restarted.get(task_id)["status"], "queued")
            restarted._flags[task_id] = {"cancel": False, "finish": False, "halt": False}
            restarted._run(task_id)
            final = restarted.get(task_id)
            self.assertEqual(final["status"], "done", final.get("error"))
            self.assertEqual(final["coder_artifact_retry_count"], 1)
            self.assertFalse(final["coder_artifact_retry_pending"])
            self.assertTrue((restarted.store.workdir(task_id) / "files" /
                             "src" / "recovered.py").is_file())

    def test_coder_fails_after_one_retry_if_no_artifact_is_saved(self):
        calls = 0

        def ask_fn(_system, _turns, declarations):
            nonlocal calls
            calls += 1
            if calls == 2:
                self.assertEqual([item["name"] for item in declarations], ["write_file"])
            return {"text": "The task is complete.", "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = _engine(root, ask_fn)
            task = engine.start("Create a file", agent="coder", deliver="silent")
            engine._flags[task["id"]] = {"cancel": False, "finish": False, "halt": False}
            engine._run(task["id"])
            final = engine.get(task["id"])
            self.assertEqual(final["status"], "failed")
            self.assertEqual(calls, 2)
            self.assertEqual(final["coder_artifact_retry_count"], 1)
            self.assertFalse(final["coder_artifact_retry_pending"])
            self.assertIn("no non-empty regular files", final["error"])
            self.assertFalse((engine.store.workdir(task["id"]) / "files").exists())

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

    def test_scheduler_orchestrates_research_coding_verification_and_synthesis(self):
        calls = {"parent": 0, "coder": 0, "verifier": 0}
        parent_id = ""

        def ask_fn(system, turns, _decls):
            if "[YOUR ROLE: Researcher]" in system:
                return {"text": "Found the acceptance criterion: return the answer 42.", "calls": []}
            if "[YOUR ROLE: Coder]" in system:
                calls["coder"] += 1
                if calls["coder"] == 1:
                    return {"text": "Writing a testable implementation.", "calls": [{
                        "id": "write-answer", "name": "write_file",
                        "args": {"path": "test_answer.py",
                                 "content": "def test_answer():\n    assert 42 == 42\n"},
                    }]}
                return {"text": "Created the Python test candidate.", "calls": []}
            if "[YOUR ROLE: Independent verifier]" in system:
                calls["verifier"] += 1
                if calls["verifier"] == 1:
                    return {"text": "Running the isolated candidate-test execution check.", "calls": [{
                        "id": "verify-answer", "name": "verify_project", "args": {},
                    }]}
                return {"text": "Candidate-authored pytest tests passed, but requested behavior remains "
                                "unverified without separate acceptance criteria.", "calls": []}

            calls["parent"] += 1
            if calls["parent"] == 1:
                return {"text": "I am assigning the research phase.", "calls": [{
                    "id": "delegate-research", "name": "delegate_task",
                    "args": {"agent": "researcher", "task": "Find the acceptance criterion for answer.py"},
                }]}
            if calls["parent"] == 2:
                self.assertTrue(any(r.get("name") == "delegate_task" for turn in turns
                                    if turn.get("role") == "tool" for r in turn.get("results", [])))
                return {"text": "Research is complete; checking its finding.", "calls": [{
                    "id": "status-research", "name": "delegation_status", "args": {},
                }]}
            if calls["parent"] == 3:
                research_status = next(r["result"] for turn in turns if turn.get("role") == "tool"
                                       for r in turn.get("results", [])
                                       if r.get("name") == "delegation_status")
                self.assertIn("acceptance criterion: return the answer 42", research_status)
                research_id = engine.get(parent_id)["children"][0]
                return {"text": "Passing the verified requirement to the coder.", "calls": [{
                    "id": "delegate-coder", "name": "delegate_task",
                    "args": {"agent": "coder", "task": "Implement test_answer.py for answer 42",
                             "depends_on": [research_id]},
                }]}
            if calls["parent"] == 4:
                return {"text": "All specialists returned; checking artifacts and verification.", "calls": [{
                    "id": "status-final", "name": "delegation_status", "args": {},
                }]}

            status = next(r["result"] for turn in turns if turn.get("role") == "tool"
                          for r in turn.get("results", [])
                          if r.get("name") == "delegation_status"
                          and "Candidate-authored pytest tests passed" in r.get("result", ""))
            rows = json.loads(status)
            self.assertEqual([row["agent"] for row in rows], ["researcher", "coder", "verifier"])
            self.assertTrue(all(row["status"] == "done" for row in rows))
            self.assertEqual(rows[1]["depends_on"], [rows[0]["task_id"]])
            self.assertEqual(rows[2]["depends_on"], [rows[1]["task_id"]])
            candidate = next(Path(engine.store.workdir(parent_id) / artifact)
                             for artifact in rows[1]["artifacts"]
                             if artifact.endswith("test_answer.py"))
            self.assertIn("assert 42 == 42", candidate.read_text(encoding="utf-8"))
            return {"text": "The researcher found the requirement and the coder produced the candidate. "
                            "Its own pytest test passed, but the requested behavior remains unverified "
                            "because no independent acceptance test was provided. The artifact is available.",
                    "calls": []}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = _engine(root, ask_fn)
            parent = engine.start("Research, implement and verify a tiny answer project", deliver="silent")
            parent_id = parent["id"]
            engine.max_parallel = 2
            engine._tick = 0.01
            from core.codex_verifier import Verification
            verification = Verification(
                passed=True, command="python -m pytest -q", exit_code=0,
                source_sha256="b" * 64, elapsed_seconds=0.05, summary="1 passed", files=1)

            def verify(candidate, profile, **_kwargs):
                self.assertEqual(profile, "python_pytest")
                self.assertEqual((candidate / "test_answer.py").read_text(encoding="utf-8"),
                                 "def test_answer():\n    assert 42 == 42\n")
                return verification

            try:
                with patch("core.codex_verifier.verify_candidate", side_effect=verify), \
                        patch("providers.llm_codex_cli.configured_model", return_value="codex-cli"):
                    engine.start_scheduler()
                    deadline = time.monotonic() + 8
                    while time.monotonic() < deadline:
                        state = engine.get(parent_id)
                        if state and state["status"] in ("done", "failed", "cancelled"):
                            break
                        time.sleep(0.02)
                final = engine.get(parent_id)
                self.assertEqual(final["status"], "done", final.get("error"))
                self.assertIn("requested behavior remains unverified", final["result"])
                self.assertEqual(len(final["children"]), 3)
                self.assertEqual([engine.get(tid)["agent"] for tid in final["children"]],
                                 ["researcher", "coder", "verifier"])
                self.assertTrue(all(engine.get(tid)["status"] == "done" for tid in final["children"]))
                report = Path(final["report"]).read_text(encoding="utf-8")
                self.assertIn("## Delivered artifacts", report)
                self.assertIn("test_answer.py", report)
                self.assertGreaterEqual(calls["parent"], 5)
                self.assertGreaterEqual(calls["verifier"], 2)
            finally:
                engine.shutdown(wait=2)


if __name__ == "__main__":
    unittest.main()
