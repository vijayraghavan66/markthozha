"""Loopback-only static preview security checks; no browser is opened."""
from __future__ import annotations

import tempfile
import unittest
import urllib.error
import urllib.request
from pathlib import Path

from core.preview_server import PreviewRefused, start_static_preview, stop_static_preview


class StaticPreviewTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "projects"
        self.project = self.root / "site"
        self.project.mkdir(parents=True)
        (self.project / "index.html").write_text(
            "<!doctype html><title>Fixture</title><p>preview works</p>", encoding="utf-8")
        (self.project / ".secret").write_text("must stay hidden", encoding="utf-8")

    def tearDown(self):
        stop_static_preview(self.project)
        self.temp.cleanup()

    def test_serves_only_loopback_static_content_with_restrictive_headers(self):
        info = start_static_preview(self.project, approved_root=self.root)
        response = urllib.request.urlopen(info.url, timeout=2)
        body = response.read().decode("utf-8")
        self.assertIn("preview works", body)
        self.assertEqual(response.headers.get("Content-Security-Policy"),
                         "default-src 'self'; connect-src 'none'; img-src 'self' data:; "
                         "media-src 'self'; style-src 'self' 'unsafe-inline'; "
                         "script-src 'self' 'unsafe-inline'; font-src 'self' data:; "
                         "form-action 'none'; frame-ancestors 'none'; object-src 'none'; base-uri 'none'")
        self.assertEqual(response.headers.get("X-Content-Type-Options"), "nosniff")
        self.assertTrue(info.url.startswith("http://127.0.0.1:"))

    def test_denies_hidden_files_and_mutating_methods(self):
        info = start_static_preview(self.project, approved_root=self.root)
        with self.assertRaises(urllib.error.HTTPError) as hidden:
            urllib.request.urlopen(info.url + ".secret", timeout=2)
        self.assertEqual(hidden.exception.code, 404)
        request = urllib.request.Request(info.url, data=b"x", method="POST")
        with self.assertRaises(urllib.error.HTTPError) as post:
            urllib.request.urlopen(request, timeout=2)
        self.assertEqual(post.exception.code, 405)

    def test_refuses_outside_symlink_and_missing_index(self):
        with self.assertRaises(PreviewRefused):
            start_static_preview(Path(self.temp.name) / "outside", approved_root=self.root)
        link = self.root / "linked"
        link.symlink_to(self.project, target_is_directory=True)
        with self.assertRaises(PreviewRefused):
            start_static_preview(link, approved_root=self.root)
        empty = self.root / "empty"
        empty.mkdir()
        with self.assertRaises(PreviewRefused):
            start_static_preview(empty, approved_root=self.root)

    def test_serves_nested_build_output_and_project_stop_releases_it(self):
        build = self.project / ".thozha-build" / "verified-output"
        build.mkdir(parents=True)
        (build / "index.html").write_text("<title>Built app</title>", encoding="utf-8")
        info = start_static_preview(build, approved_root=self.root)
        self.assertIn("Built app", urllib.request.urlopen(info.url, timeout=2).read().decode())
        # The user controls preview lifetime at the project level, including a
        # nested build directory selected automatically by the React profile.
        self.assertTrue(stop_static_preview(self.project))
        self.assertFalse(stop_static_preview(build))

    def test_refuses_nested_symlink_components(self):
        outside = Path(self.temp.name) / "outside"
        outside.mkdir()
        (outside / "index.html").write_text("outside", encoding="utf-8")
        link = self.project / ".thozha-build"
        link.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(PreviewRefused):
            start_static_preview(link / "dist", approved_root=self.root)

    def test_stop_releases_the_loopback_port(self):
        info = start_static_preview(self.project, approved_root=self.root)
        self.assertTrue(stop_static_preview(self.project))
        with self.assertRaises((urllib.error.URLError, ConnectionError, TimeoutError)):
            urllib.request.urlopen(info.url, timeout=1)


if __name__ == "__main__":
    unittest.main()
