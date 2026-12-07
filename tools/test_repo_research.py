"""Public GitHub repository research contract and evidence tests."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from actions import repo_research
from core.tasks.tools import TaskTools


class FakeResponse:
    def __init__(self, status=200, *, payload=None, text="", headers=None):
        self.status_code = status
        self._payload = payload
        self.text = text
        self.headers = headers or {"Content-Type": "application/json"}

    def json(self):
        if isinstance(self._payload, Exception):
            raise self._payload
        return self._payload

    def iter_content(self, chunk_size=65536):
        raw = self.text.encode("utf-8")
        for offset in range(0, len(raw), chunk_size):
            yield raw[offset:offset + chunk_size]

    def close(self):
        pass


def metadata():
    return {
        "full_name": "octo/example", "description": "A test project",
        "default_branch": "main", "license": {"spdx_id": "MIT"},
        "created_at": "2022-01-01T00:00:00Z", "updated_at": "2026-12-01T00:00:00Z",
        "stargazers_count": 12, "forks_count": 3, "open_issues_count": 2,
        "topics": ["research", "demo"],
    }


class GitHubResearchTests(unittest.TestCase):
    def test_accepts_repository_slug_and_canonical_url(self):
        self.assertEqual(repo_research._repository("octo/example.git"), ("octo", "example"))
        self.assertEqual(repo_research._repository("https://github.com/octo/example"),
                         ("octo", "example"))

    def test_rejects_non_github_hosts_and_path_injection(self):
        for value in ("https://evil.example/octo/example", "octo/example/../../secret",
                      "http://127.0.0.1/octo/example", "octo"):
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    repo_research._repository(value)

    def test_returns_primary_sources_and_readme_excerpt_as_untrusted_content(self):
        replies = [
            FakeResponse(payload=metadata()),
            FakeResponse(payload={"Python": 900, "Rust": 100}),
            FakeResponse(text="# Example\n\nA project README with a real purpose.",
                         headers={"Content-Type": "text/plain; charset=utf-8"}),
            FakeResponse(payload={"tag_name": "v1.2.0", "published_at": "2026-12-01",
                                  "name": "Release 1.2", "body": "Fixes and improvements.",
                                  "html_url": "https://github.com/octo/example/releases/tag/v1.2.0"}),
        ]
        with patch("requests.get", side_effect=replies) as get:
            result = repo_research.repo_research({"repository": "octo/example"})

        self.assertIn("<<<UNTRUSTED source=web>>>", result)
        self.assertIn("MIT", result)
        self.assertIn("Python (90%)", result)
        self.assertIn("A project README with a real purpose", result)
        self.assertIn("v1.2.0", result)
        self.assertIn("https://github.com/octo/example#readme", result)
        self.assertIn("api.github.com/repos/octo/example", result)
        self.assertEqual(get.call_count, 4)
        for call in get.call_args_list:
            headers = call.kwargs["headers"]
            self.assertNotIn("Authorization", headers)
            self.assertFalse(call.kwargs["allow_redirects"])
            self.assertEqual(call.kwargs["timeout"], (3.0, 10.0))

    def test_latest_release_404_is_reported_as_no_release(self):
        replies = [FakeResponse(payload=metadata()),
                   FakeResponse(payload={}),
                   FakeResponse(text="# Readme", headers={"Content-Type": "text/plain"}),
                   FakeResponse(status=404)]
        with patch("requests.get", side_effect=replies):
            result = repo_research.repo_research({"repository": "octo/example"})
        self.assertIn("No published release found", result)

    def test_private_or_missing_repository_error_does_not_claim_success(self):
        with patch("requests.get", return_value=FakeResponse(status=404)):
            result = repo_research.repo_research({"repository": "octo/secret"})
        self.assertIn("HTTP 404", result)
        self.assertNotIn("<<<UNTRUSTED", result)

    def test_oversized_readme_is_rejected_before_downloading(self):
        large = FakeResponse(text="", headers={
            "Content-Type": "text/plain",
            "Content-Length": str(repo_research._MAX_README_BYTES + 1),
        })
        replies = [FakeResponse(payload=metadata()),
                   FakeResponse(payload={"Python": 10}),
                   large]
        with patch("requests.get", side_effect=replies):
            result = repo_research.repo_research(
                {"repository": "octo/example", "sections": ["overview", "languages", "readme"]})
        self.assertIn("README exceeds the 2 MB research limit", result)

    def test_rate_limit_is_reported_as_unavailable_evidence(self):
        with patch("requests.get", return_value=FakeResponse(
                status=403, headers={"X-RateLimit-Remaining": "0"})):
            result = repo_research.repo_research({"repository": "octo/example"})
        self.assertIn("rate limit is exhausted", result)
        self.assertNotIn("<<<UNTRUSTED", result)

    def test_researcher_background_profile_gets_repository_tool(self):
        with tempfile.TemporaryDirectory() as root:
            tools = TaskTools(workdir=Path(root),
                              wanted=["search_web", "fetch_page", "repo_research"], log=lambda _x: None)
            names = {decl["name"] for decl in tools.declarations()}
            self.assertIn("repo_research", names)
            with patch("requests.get", return_value=FakeResponse(payload=metadata())):
                result = tools.execute("repo_research", {"repository": "octo/example",
                                                           "sections": ["overview"]})
            self.assertIn("octo/example", result)
            self.assertIn("<<<UNTRUSTED", result)

    def test_repo_research_disables_personal_memory_for_web_agents(self):
        with tempfile.TemporaryDirectory() as root:
            tools = TaskTools(workdir=Path(root),
                              wanted=["repo_research", "recall_memory"], log=lambda _x: None)
            self.assertTrue(tools.has_web)
            self.assertNotIn("recall_memory", tools.names)


if __name__ == "__main__":
    unittest.main()
