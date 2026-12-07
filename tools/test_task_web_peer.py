"""Deterministic checks for actual-peer validation in public page fetching."""
from __future__ import annotations

import unittest
from types import SimpleNamespace
from unittest.mock import patch

import requests
from core.tasks import web


class _Socket:
    def __init__(self, address):
        self.address = address

    def getpeername(self):
        return (self.address, 443)

    def close(self):
        self.closed = True


class _Response:
    def __init__(self, address, status=200, headers=None, body=b""):
        self.raw = SimpleNamespace(_connection=SimpleNamespace(sock=_Socket(address)))
        self.status_code = status
        self.headers = headers or {"Content-Type": "text/plain; charset=utf-8"}
        self.is_redirect = status in (301, 302, 303, 307, 308)
        self.encoding = "utf-8"
        self.body = body
        self.closed = False

    def iter_content(self, chunk_size=65536):
        yield self.body

    def close(self):
        self.closed = True


class _Session:
    def __init__(self, response):
        self.response = response
        self.calls = []
        self.closed = False

    def get(self, url, **kwargs):
        self.calls.append((url, kwargs))
        return self.response

    def close(self):
        self.closed = True


class PublicPeerTests(unittest.TestCase):
    def test_private_dns_answer_is_rejected_before_any_http_request(self):
        private_dns = [(None, None, None, None, ("127.0.0.1", 443))]
        with patch.object(web.socket, "getaddrinfo", return_value=private_dns):
            with patch.object(web, "_pinned_session") as create_session:
                with self.assertRaises(web.Refused):
                    web.fetch_document("https://rebound.test/")
        create_session.assert_not_called()

    def test_url_userinfo_is_rejected_before_dns_or_http(self):
        with patch.object(web.socket, "getaddrinfo") as resolve:
            with patch.object(web, "_pinned_session") as create_session:
                with self.assertRaisesRegex(web.Refused, "username or password"):
                    web.fetch_document("https://user:pass@attacker.example/path")
        resolve.assert_not_called()
        create_session.assert_not_called()

    def test_redirect_with_userinfo_does_not_send_a_second_request(self):
        response = _Response("1.1.1.1", status=302,
                             headers={"Location": "https://user:pass@attacker.example/private"})
        session = _Session(response)
        original_resolve = web._resolve_public

        def resolve(url):
            if url == "https://origin.example/start":
                return url, "1.1.1.1"
            return original_resolve(url)

        with patch.object(web, "_resolve_public", side_effect=resolve):
            with patch.object(web.socket, "getaddrinfo") as dns:
                with patch.object(web, "_pinned_session", return_value=session):
                    with self.assertRaisesRegex(web.Refused, "username or password"):
                        web.fetch_document("https://origin.example/start")
        self.assertEqual(len(session.calls), 1)
        self.assertTrue(session.closed)
        dns.assert_not_called()

    def test_public_fetch_and_redirect_use_separately_pinned_addresses(self):
        body = b"Public page text " * 20
        first = _Response("93.184.216.34", status=302,
                          headers={"Location": "https://docs.example.test/article"})
        # Some urllib3 releases release a bodyless redirect connection before
        # returning the response, leaving response.raw._connection as None.
        first.raw = None
        second = _Response("1.1.1.1", body=body)
        sessions = [_Session(first), _Session(second)]
        with patch.object(web, "_resolve_public", side_effect=[
                ("https://example.test/", "93.184.216.34"),
                ("https://docs.example.test/article", "1.1.1.1")]):
            with patch.object(web, "_pinned_session", side_effect=sessions) as create_session:
                doc = web.fetch_document("https://example.test/")
        self.assertEqual(doc["url"], "https://docs.example.test/article")
        self.assertIn("Public page text", doc["text"])
        self.assertEqual([call.args[0] for call in create_session.call_args_list],
                         ["93.184.216.34", "1.1.1.1"])
        self.assertTrue(all(session.closed for session in sessions))

    def test_rebinding_cannot_change_pinned_tcp_target(self):
        public_dns = [(None, None, None, None, ("93.184.216.34", 443))]
        rebound_private = [(None, None, None, None, ("127.0.0.1", 443))]
        with patch.object(web.socket, "getaddrinfo", side_effect=[public_dns, rebound_private]) as dns:
            with patch("urllib3.util.connection.create_connection", side_effect=OSError("blocked test connect")) as connect:
                with patch("http.client.HTTPConnection.request") as send_request:
                    with self.assertRaises(web.FetchError):
                        web.fetch_document("https://rebound.test/")
        self.assertEqual(dns.call_count, 1)
        self.assertEqual(connect.call_args.args[0][0], "93.184.216.34")
        send_request.assert_not_called()

    def test_private_actual_peer_is_closed_before_http_request(self):
        session = web._pinned_session("93.184.216.34")
        sock = _Socket("127.0.0.1")
        try:
            adapter = session.get_adapter("https://example.test/")
            request = requests.Request("GET", "https://example.test/").prepare()
            pool = adapter.get_connection_with_tls_context(request, True)
            connection = pool.ConnectionCls(host=pool.host, port=443, **pool.conn_kw)
            with patch("urllib3.util.connection.create_connection", return_value=sock):
                with patch("http.client.HTTPConnection.request") as send_request:
                    with self.assertRaisesRegex(web.Refused, "did not match"):
                        connection._new_conn()
            self.assertTrue(sock.closed)
            send_request.assert_not_called()
        finally:
            session.close()

    def test_pinned_transport_keeps_origin_hostname_for_tls_and_http(self):
        session = web._pinned_session("93.184.216.34")
        try:
            adapter = session.get_adapter("https://example.test/page")
            request = requests.Request("GET", "https://example.test/page").prepare()
            pool = adapter.get_connection_with_tls_context(request, True)
            self.assertEqual(pool.host, "example.test")
            self.assertEqual(pool.conn_kw["pinned_ip"], "93.184.216.34")
            connection = pool.ConnectionCls(host=pool.host, port=pool.port, **pool.conn_kw)
            self.assertEqual(connection.host, "example.test")
            self.assertEqual(connection.pinned_ip, "93.184.216.34")
            connection.close()
        finally:
            session.close()


if __name__ == "__main__":
    unittest.main()
