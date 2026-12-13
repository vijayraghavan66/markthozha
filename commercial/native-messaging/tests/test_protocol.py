"""Offline protocol smoke tests for the compiled native host; never register it in Chrome."""
import json
import os
import struct
import subprocess
import unittest

HOST = os.environ.get("THOZHA_NATIVE_HOST")
CLIENT = "0123456789abcdef0123456789abcdef"

@unittest.skipUnless(HOST, "set THOZHA_NATIVE_HOST to a locally built executable")
class NativeHostProtocolTests(unittest.TestCase):
    def exchange(self, request):
        body = json.dumps(request, separators=(",", ":")).encode()
        proc = subprocess.run([HOST], input=struct.pack("<I", len(body)) + body,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=3, check=True)
        self.assertGreaterEqual(len(proc.stdout), 4)
        size = struct.unpack("<I", proc.stdout[:4])[0]
        self.assertEqual(len(proc.stdout), size + 4)
        return json.loads(proc.stdout[4:])

    def test_invalid_method_rejected_before_bridge(self):
        reply = self.exchange({"version": 1, "id": "req-1", "method": "shell", "payload": {}})
        self.assertEqual(reply["id"], "req-1")
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["error"]["code"], "invalid_request")

    def test_pair_requires_one_time_code(self):
        reply = self.exchange({"version": 1, "id": "req-2", "method": "pair", "payload": {"clientID": CLIENT}})
        self.assertEqual(reply["id"], "req-2")
        self.assertEqual(reply["error"]["code"], "invalid_request")

    def test_tab_id_is_numeric_and_boolean_is_rejected(self):
        good = self.exchange({"version": 1, "id": "req-4", "method": "observe",
                              "payload": {"clientID": CLIENT, "tabId": 9, "query": "Save"}})
        self.assertEqual(good["error"]["code"], "native_unavailable")
        bad = self.exchange({"version": 1, "id": "req-5", "method": "observe",
                             "payload": {"clientID": CLIENT, "tabId": True}})
        self.assertEqual(bad["error"]["code"], "invalid_request")

    def test_nested_action_requires_document_identity(self):
        good = self.exchange({"version": 1, "id": "req-6", "method": "act", "payload": {
            "clientID": CLIENT, "tabId": 9, "documentToken": "doc-1", "action": {"action": "click", "targetId": "d12"}}})
        self.assertEqual(good["error"]["code"], "native_unavailable")
        bad = self.exchange({"version": 1, "id": "req-7", "method": "act", "payload": {
            "clientID": CLIENT, "tabId": 9, "action": {"action": "click", "targetId": "d12"}}})
        self.assertEqual(bad["error"]["code"], "invalid_request")

    def test_valid_method_fails_closed_without_native_app_socket(self):
        reply = self.exchange({"version": 1, "id": "req-3", "method": "status", "payload": {"clientID": CLIENT}})
        self.assertEqual(reply["id"], "req-3")
        self.assertEqual(reply["error"]["code"], "native_unavailable")

    def test_one_persistent_native_host_handles_sequential_frames(self):
        proc = subprocess.Popen([HOST], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        requests = [
            {"version": 1, "id": "frame-1", "method": "unknown", "payload": {}},
            {"version": 1, "id": "frame-2", "method": "status", "payload": {"clientID": CLIENT}},
            {"version": 1, "id": "frame-3", "method": "pair", "payload": {"clientID": CLIENT}},
        ]
        try:
            frames = []
            for request in requests:
                body = json.dumps(request, separators=(",", ":")).encode()
                frames.append(struct.pack("<I", len(body)) + body)
            proc.stdin.write(b"".join(frames)); proc.stdin.close()
            replies = []
            for expected_id in ("frame-1", "frame-2", "frame-3"):
                header = proc.stdout.read(4)
                self.assertEqual(len(header), 4)
                size = struct.unpack("<I", header)[0]
                body = proc.stdout.read(size)
                self.assertEqual(len(body), size)
                response = json.loads(body)
                self.assertEqual(response["id"], expected_id)
                replies.append(response)
            self.assertEqual(proc.wait(timeout=3), 0)
            self.assertEqual([r["error"]["code"] for r in replies],
                             ["invalid_request", "native_unavailable", "invalid_request"])
        finally:
            if proc.poll() is None:
                proc.kill(); proc.wait()
            if proc.stdout: proc.stdout.close()
            if proc.stderr: proc.stderr.close()

if __name__ == "__main__":
    unittest.main()
