"""Thozha 5.2: authenticated conversation sync between the Mac and the phone.

Real pairing (phone key proof + owner approval + claim) over the real loopback
HTTP server; temp stores only."""
import tempfile
import unittest
from pathlib import Path

from core.companion.conversations import CompanionConversationAdapter
from core.companion.http_server import start_companion_http_server
from core.companion.pairing import PairingAuthority
from core.tasks.companion import CompanionTaskAdapter
from core.tasks.engine import TaskEngine
from memory.conversation_history import ConversationHistory
from memory.conversations import ConversationStore
from tools import test_companion_http as _http
from tools.test_companion_http import _SecretStore, _request


class ConversationSyncTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        agents = Path(__file__).resolve().parent.parent / "agents"
        self.engine = TaskEngine(root / "tasks", root / "reports", [agents], autostart=False,
                                 context_fn=lambda: {"assistant_name": "T", "user_name": "", "language": ""},
                                 ask_fn=lambda *_: {"text": "unused"})
        self.authority = PairingAuthority(root / "companion", secret_store=_SecretStore())
        self.tasks = CompanionTaskAdapter(self.engine, root / "companion" / "requests.sqlite3")
        self.hist = ConversationHistory(root / "history.jsonl")
        self.store = ConversationStore(root / "conversations.json", history=self.hist)
        self.mac_chat = self.store.create("Mac chat")
        self.conv = CompanionConversationAdapter(self.store, self.hist, self.tasks,
                                                 instructions=lambda: [])
        self.server = start_companion_http_server(
            self.authority, self.tasks, enabled=True, host="127.0.0.1", port=0,
            request_timeout=0.5, conversation_adapter=self.conv)
        host, port = self.server.address
        self.base = f"http://{host}:{port}"

    def tearDown(self):
        self.server.close()
        self.tmp.cleanup()

    _pair = _http.CompanionHttpTests._pair

    def test_requires_paired_device(self):
        code, _ = _request(self.base, "GET", "/v1/jarvis/conversations")
        self.assertEqual(code, 401)
        code, _ = _request(self.base, "GET", "/v1/jarvis/conversations", token="not-a-token")
        self.assertEqual(code, 401)

    def test_list_create_send_and_ownership(self):
        device, token = self._pair()
        self.hist.append(self.mac_chat, "user", "hello from the mac")
        code, listed = _request(self.base, "GET", "/v1/jarvis/conversations", token=token)
        self.assertEqual(code, 200)
        self.assertEqual(listed["api_version"], 1)
        self.assertIn(self.mac_chat, [c["id"] for c in listed["conversations"]])

        body = {"title": "Phone chat", "idempotency_key": "create-key-0000001"}
        code, created = _request(self.base, "POST", "/v1/jarvis/conversations", body, token)
        self.assertEqual(code, 201)
        cid = created["conversation"]["id"]
        self.assertEqual(self.store.active(), self.mac_chat)   # phone never hijacks the Mac chat
        code, again = _request(self.base, "POST", "/v1/jarvis/conversations", body, token)
        self.assertEqual(again["conversation"]["id"], cid)
        self.assertTrue(again["idempotent_replay"])

        msg = {"text": "summarise my notes", "idempotency_key": "msg-key-000000001"}
        code, sent = _request(self.base, "POST", f"/v1/jarvis/conversations/{cid}/messages", msg, token)
        self.assertEqual(code, 202, sent)
        self.assertEqual(sent["delivery"], "queued_as_task")     # not claimed as answered
        self.assertEqual(sent["task"]["conversation_id"], cid)
        self.assertIn(sent["task"]["state"], {"queued", "pending"})
        code, dup = _request(self.base, "POST", f"/v1/jarvis/conversations/{cid}/messages", msg, token)
        self.assertTrue(dup["idempotent_replay"])
        self.assertEqual(dup["task"]["id"], sent["task"]["id"])
        # The same key cannot be replayed into another chat.
        code, _ = _request(self.base, "POST", f"/v1/jarvis/conversations/{self.mac_chat}/messages",
                           msg, token)
        self.assertEqual(code, 422)
        stored = [t for t in self.engine.store.all() if t.get("conversation_id") == cid]
        self.assertEqual(len(stored), 1)

        code, page = _request(self.base, "GET", f"/v1/jarvis/conversations/{cid}/messages", token=token)
        self.assertEqual([m["text"] for m in page["messages"]], ["summarise my notes"])   # once
        code, mac = _request(self.base, "GET", f"/v1/jarvis/conversations/{self.mac_chat}/messages",
                             token=token)
        self.assertEqual([m["text"] for m in mac["messages"]], ["hello from the mac"])   # isolated

    def test_cursor_resume_and_resync(self):
        _device, token = self._pair()
        rows = [self.hist.append(self.mac_chat, "user", f"m{i}") for i in range(5)]
        path = f"/v1/jarvis/conversations/{self.mac_chat}/messages"
        code, page = _request(self.base, "GET", f"{path}?after={rows[1]['id']}&limit=2", token=token)
        self.assertEqual([m["text"] for m in page["messages"]], ["m2", "m3"])
        self.assertTrue(page["has_more"])
        code, page = _request(self.base, "GET", f"{path}?after={'0' * 32}", token=token)
        self.assertTrue(page["resync"])
        code, _ = _request(self.base, "GET", f"{path}?after=../x", token=token)
        self.assertEqual(code, 400)
        code, _ = _request(self.base, "GET", f"/v1/jarvis/conversations/{'f' * 32}/messages", token=token)
        self.assertEqual(code, 404)

    def test_revoked_device_is_rejected(self):
        device, token = self._pair()
        self.authority.revoke(device)
        code, _ = _request(self.base, "GET", "/v1/jarvis/conversations", token=token)
        self.assertEqual(code, 401)

    def test_instructions_route_has_no_personal_memory(self):
        _device, token = self._pair()
        code, body = _request(self.base, "GET", "/v1/jarvis/context/instructions", token=token)
        self.assertEqual(code, 200)
        self.assertEqual(set(body), {"api_version", "revision", "instructions"})


if __name__ == "__main__":
    unittest.main()
