"""Public GitHub repository research contract and evidence tests."""
from __future__ import annotations

import tempfile
import unittest
import base64
import json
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
        body = self.text if self.text else json.dumps(self._payload)
        raw = body.encode("utf-8")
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
    def setUp(self):
        repo_research.clear_response_cache()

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

    def test_primary_limit_reports_reset_and_does_not_retry(self):
        import time
        reset = int(time.time()) + 3600
        response = FakeResponse(status=403, headers={
            "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": str(reset),
            "X-RateLimit-Resource": "core",
        })
        with patch("requests.get", return_value=response) as get:
            result = repo_research.repo_research({"repository": "octo/example"})
        self.assertIn("primary core rate limit is exhausted", result)
        self.assertIn("No further GitHub requests were sent", result)
        self.assertIn("GH_TOKEN or GITHUB_TOKEN", result)
        self.assertEqual(get.call_count, 1)
        self.assertNotIn("<<<UNTRUSTED", result)

    def test_secondary_limit_honors_retry_after_and_stops_remaining_calls(self):
        replies = [FakeResponse(payload=metadata()), FakeResponse(
            status=403, headers={"Retry-After": "23"})]
        with patch("requests.get", side_effect=replies) as get:
            result = repo_research.repo_research({
                "repository": "octo/example",
                "sections": ["overview", "languages", "readme", "release"],
            })
        self.assertIn("secondary or abuse rate limit", result)
        self.assertIn("Wait at least 23 seconds", result)
        self.assertIn("no automatic retry was made", result.casefold())
        self.assertEqual(get.call_count, 2)

    def test_successful_metadata_is_reused_from_bounded_short_lived_cache(self):
        with patch("requests.get", return_value=FakeResponse(payload=metadata())) as get:
            first = repo_research.repo_research({
                "repository": "octo/example", "sections": ["overview"]})
            second = repo_research.repo_research({
                "repository": "octo/example", "sections": ["overview"]})
        self.assertIn("octo/example", first)
        self.assertIn("1 cache hits", second)
        self.assertEqual(get.call_count, 1)

    def test_optional_environment_token_is_sent_but_never_returned(self):
        secret = "ghp_example_do_not_log"
        with patch.dict("os.environ", {"GH_TOKEN": secret}, clear=False):
            with patch("requests.get", return_value=FakeResponse(payload=metadata())) as get:
                result = repo_research.repo_research({
                    "repository": "octo/example", "sections": ["overview"]})
        self.assertEqual(get.call_args.kwargs["headers"]["Authorization"],
                         f"Bearer {secret}")
        self.assertNotIn(secret, result)

    def test_authenticated_responses_are_never_shared_through_cache(self):
        responses = [FakeResponse(payload=metadata()), FakeResponse(payload=metadata())]
        with patch("requests.get", side_effect=responses) as get:
            for token in ("token-identity-A", "token-identity-B"):
                with patch.dict("os.environ", {"GH_TOKEN": token}, clear=False):
                    repo_research.repo_research({"repository": "octo/example", "sections": ["overview"]})
        self.assertEqual(get.call_count, 2)
        self.assertFalse(any(call.args[0].endswith("/languages") for call in get.call_args_list))
        self.assertEqual([call.kwargs["headers"]["Authorization"] for call in get.call_args_list],
                         ["Bearer token-identity-A", "Bearer token-identity-B"])

    def test_private_repository_metadata_is_rejected_even_with_token(self):
        private = {**metadata(), "private": True}
        with patch.dict("os.environ", {"GITHUB_TOKEN": "test-private-scope"}, clear=False):
            with patch("requests.get", return_value=FakeResponse(payload=private)) as get:
                result = repo_research.repo_research({
                    "repository": "octo/example", "paths": ["src/main.py"]})
                compare = repo_research.repo_research({
                    "repositories": ["octo/example", "octo/another"]})
        self.assertIn("private repositories are outside public research scope", result)
        self.assertIn("private repositories are outside public research scope", compare)
        # The normal request and two comparison metadata requests; no file or
        # language endpoint is reached for private metadata.
        self.assertEqual(get.call_count, 3)
        self.assertFalse(any(call.args[0].endswith("/languages") for call in get.call_args_list))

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

    def test_selected_file_is_retrieved_from_contents_api_with_source_link(self):
        body = "def main():\n    return 'hello'\n"
        entry = {"type": "file", "encoding": "base64",
                 "content": base64.b64encode(body.encode()).decode(),
                 "size": len(body),
                 "html_url": "https://github.com/octo/example/blob/main/src/main.py"}
        with patch("requests.get", side_effect=[FakeResponse(payload=metadata()),
                                                  FakeResponse(payload=entry)]) as get:
            result = repo_research.repo_research({
                "repository": "octo/example", "sections": ["overview"],
                "paths": ["src/main.py"]})
        self.assertIn("def main():", result)
        self.assertIn("https://github.com/octo/example/blob/main/src/main.py", result)
        self.assertEqual(get.call_count, 2)
        self.assertNotIn("Authorization", get.call_args_list[1].kwargs["headers"])

    def test_path_validation_rejects_traversal_and_url_syntax(self):
        for path in ("../secret", "src//main.py", "https://evil.test/file", "src/./main.py"):
            with self.subTest(path=path):
                result = repo_research.repo_research({
                    "repository": "octo/example", "paths": [path]})
                self.assertIn("repository paths", result)

    def test_directory_exploration_is_bounded_and_source_linked(self):
        entries = [{"type": "file", "name": f"file-{i}.py", "path": f"src/file-{i}.py"}
                   for i in range(repo_research._MAX_DIRECTORY_ENTRIES + 2)]
        with patch("requests.get", side_effect=[FakeResponse(payload=metadata()),
                                                  FakeResponse(payload=entries)]) as get:
            result = repo_research.repo_research({
                "repository": "octo/example", "sections": ["directory"],
                "directory": "src"})
        self.assertIn("src/file-0.py", result)
        self.assertIn("Only the first 40 entries", result)
        self.assertIn("https://github.com/octo/example/tree/main/src", result)
        self.assertEqual(get.call_count, 2)

    def test_dependencies_retrieve_actual_manifest_with_source_link(self):
        manifest = '{"dependencies":{"react":"^19.0.0"}}'
        entry = {"type": "file", "name": "package.json", "path": "package.json",
                 "encoding": "base64", "content": base64.b64encode(manifest.encode()).decode(),
                 "size": len(manifest),
                 "html_url": "https://github.com/octo/example/blob/main/package.json"}
        root = [{"type": "file", "name": "package.json", "path": "package.json"}]
        with patch("requests.get", side_effect=[FakeResponse(payload=metadata()),
                                                  FakeResponse(payload=root),
                                                  FakeResponse(payload=entry)]) as get:
            result = repo_research.repo_research({
                "repository": "octo/example", "sections": ["dependencies"]})
        self.assertIn('"react":"^19.0.0"', result)
        self.assertIn("https://github.com/octo/example/blob/main/package.json", result)
        self.assertEqual(get.call_count, 3)

    def test_compares_multiple_repositories_using_live_endpoint_data(self):
        a = {**metadata(), "full_name": "octo/a", "description": "A"}
        b = {**metadata(), "full_name": "octo/b", "description": "B",
             "license": {"spdx_id": "Apache-2.0"}}
        replies = [FakeResponse(payload=a), FakeResponse(payload={"Python": 100}),
                   FakeResponse(payload=b), FakeResponse(payload={"TypeScript": 100})]
        with patch("requests.get", side_effect=replies) as get:
            result = repo_research.repo_research({"repositories": ["octo/a", "octo/b"]})
        self.assertIn("## Repository comparison", result)
        self.assertIn("octo/a", result)
        self.assertIn("octo/b", result)
        self.assertIn("Apache-2.0", result)
        self.assertIn("TypeScript (100%)", result)
        self.assertEqual(get.call_count, 4)

    def test_source_file_limit_is_enforced_before_network_access(self):
        with patch("requests.get") as get:
            result = repo_research.repo_research({
                "repository": "octo/example",
                "paths": [f"src/{i}.py" for i in range(repo_research._MAX_SOURCE_FILES + 1)]})
        self.assertIn("select up to 5", result)
        get.assert_not_called()


if __name__ == "__main__":
    unittest.main()
