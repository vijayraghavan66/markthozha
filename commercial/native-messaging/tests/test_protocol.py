"""Offline protocol smoke tests for the compiled native host; never register it in Chrome."""
import json
import os
import struct
import subprocess
import unittest

HOST = os.environ.get("THOZHA_NATIVE_HOST")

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
        self.assertEqual(reply["error"], "invalid_request")

    def test_pair_requires_one_time_code(self):
        reply = self.exchange({"version": 1, "id": "req-2", "method": "pair", "payload": {}})
        self.assertEqual(reply["id"], "req-2")
        self.assertEqual(reply["error"], "invalid_request")

    def test_valid_method_fails_closed_without_native_app_socket(self):
        reply = self.exchange({"version": 1, "id": "req-3", "method": "status", "payload": {}})
        self.assertEqual(reply["id"], "req-3")
        self.assertEqual(reply["error"], "native_unavailable")

if __name__ == "__main__":
    unittest.main()
