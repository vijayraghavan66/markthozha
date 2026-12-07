"""Read-only, evidence-bearing research for public GitHub repositories.

This action uses GitHub's public REST API with optional environment-based
authentication. It is intended to
give the assistant primary-source facts and README material to analyze, not to
run repository code or clone arbitrary projects.
"""
from __future__ import annotations

import base64
import json
import os
import re
import threading
import time
from collections import OrderedDict
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from urllib.parse import quote, urlparse

from core import outcome

_API = "https://api.github.com"
_UA = "Mark-Thozha-Repository-Research/1.0"
_OWNER_RE = re.compile(r"^[A-Za-z0-9_.-]{1,100}$")
_REPO_RE = re.compile(r"^[A-Za-z0-9_.-]{1,100}$")
_ALLOWED = {"overview", "readme", "languages", "release", "commits",
            "files", "directory", "dependencies", "compare"}
_DEFAULT = ("overview", "readme", "languages", "release")
_MAX_README_BYTES = 2_000_000
_MAX_JSON_BYTES = 600_000
_MAX_SOURCE_BYTES = 240_000
_MAX_TOTAL_BYTES = 4_000_000
_MAX_API_CALLS = 18
_MAX_SOURCE_FILES = 5
_MAX_DIRECTORY_ENTRIES = 40
_MAX_MANIFESTS = 5
_MAX_REPOSITORIES = 3
_MAX_EXCERPT_CHARS = 12_000
_CACHE_TTL_SECONDS = 180
_CACHE_MAX_ENTRIES = 96
_CACHE_MAX_BYTES = 4_000_000
_MANIFESTS = {
    "package.json", "package-lock.json", "pyproject.toml", "requirements.txt",
    "Pipfile", "poetry.lock", "setup.cfg", "Cargo.toml", "go.mod",
    "pom.xml", "build.gradle", "build.gradle.kts", "composer.json", "Gemfile",
}


_CACHE_LOCK = threading.RLock()
_RESPONSE_CACHE: OrderedDict[tuple[str, str], tuple[float, dict, bytes]] = OrderedDict()
_RESPONSE_CACHE_BYTES = 0


def clear_response_cache() -> None:
    """Clear the bounded in-process GitHub response cache (also useful in tests)."""
    global _RESPONSE_CACHE_BYTES
    with _CACHE_LOCK:
        _RESPONSE_CACHE.clear()
        _RESPONSE_CACHE_BYTES = 0


class _CachedResponse:
    """Small requests.Response-compatible view over a cached successful body."""
    def __init__(self, headers: dict, body: bytes):
        self.status_code = 200
        self.headers = headers
        self._thozha_bounded_content = body
        self._thozha_truncated = False
        self.text = body.decode("utf-8", errors="replace")

    def json(self):
        return json.loads(self._thozha_bounded_content.decode("utf-8", errors="strict"))

    def iter_content(self, chunk_size=65536):
        for offset in range(0, len(self._thozha_bounded_content), chunk_size):
            yield self._thozha_bounded_content[offset:offset + chunk_size]

    def close(self):
        pass


def _cache_get(key: tuple[str, str]):
    now = time.monotonic()
    with _CACHE_LOCK:
        entry = _RESPONSE_CACHE.get(key)
        if entry is None:
            return None
        expiry, headers, body = entry
        if expiry <= now:
            global _RESPONSE_CACHE_BYTES
            _RESPONSE_CACHE_BYTES -= len(body)
            del _RESPONSE_CACHE[key]
            return None
        _RESPONSE_CACHE.move_to_end(key)
        return _CachedResponse(dict(headers), body)


def _cache_put(key: tuple[str, str], response, body: bytes) -> None:
    global _RESPONSE_CACHE_BYTES
    if not body or len(body) > _CACHE_MAX_BYTES:
        return
    now = time.monotonic()
    with _CACHE_LOCK:
        old = _RESPONSE_CACHE.pop(key, None)
        if old:
            _RESPONSE_CACHE_BYTES -= len(old[2])
        _RESPONSE_CACHE[key] = (now + _CACHE_TTL_SECONDS,
                                dict(response.headers), bytes(body))
        _RESPONSE_CACHE_BYTES += len(body)
        while (_RESPONSE_CACHE and
               (len(_RESPONSE_CACHE) > _CACHE_MAX_ENTRIES
                or _RESPONSE_CACHE_BYTES > _CACHE_MAX_BYTES)):
            _old_key, _old = _RESPONSE_CACHE.popitem(last=False)
            _RESPONSE_CACHE_BYTES -= len(_old[2])


class _RequestBudget:
    """Bound one research invocation across all GitHub endpoints."""

    def __init__(self):
        self.calls = 0
        self.bytes = 0
        self.cache_hits = 0
        self.blocked: str | None = None

    def start(self):
        if self.blocked:
            raise GitHubResearchError(self.blocked)
        if self.calls >= _MAX_API_CALLS:
            raise GitHubResearchError("GitHub research reached its 18-request limit")
        self.calls += 1

    def account(self, size: int):
        self.bytes += max(0, int(size))
        if self.bytes > _MAX_TOTAL_BYTES:
            raise GitHubResearchError("GitHub research reached its 4 MB total download limit")


class GitHubResearchError(RuntimeError):
    pass


def _github_token() -> str:
    """Read an optional fine-grained token from the process environment only.

    The token is never included in errors, URLs, or research output. Keeping it
    out of the app's general settings avoids introducing a second secret UI;
    deployments can provide the standard GH_TOKEN or GITHUB_TOKEN variable.
    """
    for name in ("GH_TOKEN", "GITHUB_TOKEN"):
        token = str(os.environ.get(name) or "").strip()
        if token:
            return token
    return ""


def _retry_delay(response) -> int | None:
    headers = response.headers
    raw = headers.get("Retry-After") or headers.get("retry-after")
    if raw:
        try:
            return max(0, int(float(raw)))
        except (TypeError, ValueError):
            try:
                retry_at = parsedate_to_datetime(str(raw))
                if retry_at.tzinfo is None:
                    retry_at = retry_at.replace(tzinfo=timezone.utc)
                return max(0, int(retry_at.timestamp() - time.time()))
            except (TypeError, ValueError, OverflowError):
                pass
    reset = headers.get("X-RateLimit-Reset") or headers.get("x-ratelimit-reset")
    try:
        return max(0, int(float(reset)) - int(time.time())) if reset else None
    except (TypeError, ValueError, OverflowError):
        return None


def _rate_limit_message(response) -> str:
    status = int(response.status_code)
    headers = response.headers
    remaining = str(headers.get("X-RateLimit-Remaining")
                    or headers.get("x-ratelimit-remaining") or "")
    resource = str(headers.get("X-RateLimit-Resource")
                   or headers.get("x-ratelimit-resource") or "REST API")
    reset_raw = (headers.get("X-RateLimit-Reset")
                 or headers.get("x-ratelimit-reset"))
    delay = _retry_delay(response)
    if remaining == "0":
        try:
            reset = datetime.fromtimestamp(float(reset_raw), timezone.utc)
            when = reset.strftime("%Y-%m-%d %H:%M UTC")
        except (TypeError, ValueError, OverflowError, OSError):
            when = "the reset time reported by GitHub"
        wait = f" (about {delay} seconds)" if delay is not None else ""
        return (f"GitHub's primary {resource} rate limit is exhausted; retry after {when}{wait}. "
                "No further GitHub requests were sent for this research. Set GH_TOKEN or "
                "GITHUB_TOKEN in the app's launch environment to use authenticated limits.")
    if delay is not None:
        return (f"GitHub returned HTTP {status} for a secondary or abuse rate limit. "
                f"Wait at least {delay} seconds before retrying; no automatic retry was made.")
    return (f"GitHub returned HTTP {status} for a rate limit. Wait at least 60 seconds before "
            "retrying; no automatic retry was made to avoid extending the limit.")


def _repository(value: str) -> tuple[str, str]:
    """Accept owner/name or a canonical github.com repository URL only."""
    raw = str(value or "").strip()
    if not raw:
        raise ValueError("provide a public GitHub repository as owner/name or URL")
    if "://" in raw:
        parsed = urlparse(raw)
        if parsed.scheme not in ("https", "http") or (parsed.hostname or "").lower() not in (
                "github.com", "www.github.com"):
            raise ValueError("repository URL must point to github.com")
        raw = parsed.path.strip("/")
    raw = raw.removesuffix(".git").strip("/")
    parts = raw.split("/")
    if len(parts) != 2 or not _OWNER_RE.fullmatch(parts[0]) or not _REPO_RE.fullmatch(parts[1]):
        raise ValueError("repository must contain exactly an owner and repository name")
    if parts[0] in (".", "..") or parts[1] in (".", ".."):
        raise ValueError("invalid repository name")
    return parts[0], parts[1]


def _get(url: str, *, accept: str = "application/vnd.github+json",
         max_bytes: int = 0, budget: _RequestBudget | None = None):
    import requests

    token = _github_token()
    # A shared in-memory cache can otherwise return one credential's private
    # response to another identity (or an unauthenticated request). Keep the
    # cache public-only; authenticated retrieval always reaches GitHub.
    cache_key = (url, accept)
    cached = _cache_get(cache_key) if not token else None
    if cached is not None:
        if budget is not None:
            budget.cache_hits += 1
        byte_limit = int(max_bytes or (_MAX_JSON_BYTES if budget is not None else 0))
        if byte_limit and len(cached._thozha_bounded_content) > byte_limit:
            raise GitHubResearchError("Cached GitHub response exceeds this request's size limit")
        if budget is not None:
            budget.account(len(cached._thozha_bounded_content))
        return cached
    if budget is not None:
        budget.start()
    headers = {"Accept": accept, "X-GitHub-Api-Version": "2022-11-28",
               "User-Agent": _UA}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    try:
        response = requests.get(
            url,
            headers=headers,
            timeout=(3.0, 10.0),
            allow_redirects=False,
            stream=bool(max_bytes or budget is not None),
        )
    except Exception as exc:
        raise GitHubResearchError(f"GitHub request failed ({type(exc).__name__})") from None
    if 300 <= response.status_code < 400:
        response.close()
        raise GitHubResearchError("GitHub redirected this repository; retry with its current URL")
    if response.status_code in (403, 429):
        remaining = str(response.headers.get("X-RateLimit-Remaining")
                        or response.headers.get("x-ratelimit-remaining") or "")
        # A 403 is also used for permissions and not-found cases. Treat it as a
        # rate limit only when GitHub marks exhaustion or supplies Retry-After.
        retry_after = (response.headers.get("Retry-After")
                       or response.headers.get("retry-after"))
        if response.status_code == 429 or remaining == "0" or retry_after is not None:
            message = _rate_limit_message(response)
            response.close()
            if budget is not None:
                budget.blocked = message
            raise GitHubResearchError(message)
    if response.status_code >= 400:
        response.close()
        raise GitHubResearchError(f"GitHub returned HTTP {response.status_code}")
    byte_limit = int(max_bytes or (_MAX_JSON_BYTES if budget is not None else 0))
    if byte_limit:
        try:
            declared = int(response.headers.get("Content-Length") or 0)
        except (TypeError, ValueError):
            declared = 0
        if declared > byte_limit:
            response.close()
            if byte_limit == _MAX_README_BYTES:
                raise GitHubResearchError("GitHub README exceeds the 2 MB research limit")
            raise GitHubResearchError("GitHub API response exceeds the 600 KB per-response limit")
        chunks, size, truncated = [], 0, False
        try:
            for chunk in response.iter_content(chunk_size=65536):
                if not chunk:
                    continue
                remaining = byte_limit - size
                if len(chunk) > remaining:
                    chunks.append(chunk[:remaining])
                    size += remaining
                    truncated = True
                    break
                chunks.append(chunk)
                size += len(chunk)
                if size >= byte_limit:
                    truncated = True
                    break
        finally:
            response.close()
        response._thozha_bounded_content = b"".join(chunks)
        response._thozha_truncated = truncated
        if budget is not None:
            budget.account(size)
        if not truncated and not token:
            _cache_put(cache_key, response, response._thozha_bounded_content)
    else:
        try:
            body = bytes(response.content)
        except Exception:
            body = b""
        if body and not token:
            _cache_put(cache_key, response, body)
    return response


def _json(response):
    bounded = getattr(response, "_thozha_bounded_content", None)
    if bounded is not None:
        if not bounded:
            # Tiny fake responses in tests expose a JSON object separately.
            return response.json()
        if getattr(response, "_thozha_truncated", False):
            raise GitHubResearchError("GitHub API JSON exceeded its response-size limit")
        return json.loads(bounded.decode("utf-8", errors="strict"))
    return response.json()


def _readme(url: str) -> str:
    response = _get(url, accept="application/vnd.github.raw", max_bytes=_MAX_README_BYTES)
    content_type = response.headers.get("Content-Type", "").lower()
    bounded = getattr(response, "_thozha_bounded_content", None)
    if "json" not in content_type:
        text = bounded.decode("utf-8", errors="replace") if bounded is not None else response.text
        if getattr(response, "_thozha_truncated", False):
            text += "\n[README exceeds the 2 MB fetch limit]"
        return text
    try:
        data = (response.json() if bounded is None
                else json.loads(bounded.decode("utf-8", errors="replace")))
        encoded = data.get("content") or ""
        text = base64.b64decode(encoded).decode("utf-8", errors="replace")
        return text + ("\n[README exceeds the 2 MB fetch limit]"
                       if getattr(response, "_thozha_truncated", False) else "")
    except Exception:
        return ""


def _clean_list(value) -> str:
    if not isinstance(value, dict):
        return "No language data returned."
    pairs = sorted(((str(k), int(v)) for k, v in value.items()), key=lambda row: row[1], reverse=True)
    total = sum(count for _, count in pairs)
    if not total:
        return "No language data returned."
    return ", ".join(f"{name} ({count / total:.0%})" for name, count in pairs[:12])


def _repo_path(value: str, *, allow_empty: bool = False) -> str:
    """Validate a GitHub path without accepting traversal or URL syntax."""
    raw = str(value or "").strip().strip("/")
    if not raw and allow_empty:
        return ""
    if (not raw or len(raw) > 240 or "\\" in raw or "?" in raw or "#" in raw
            or ":" in raw or any(ord(char) < 32 for char in raw)):
        raise ValueError("repository paths must be ordinary relative GitHub paths")
    parts = raw.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise ValueError("repository paths cannot contain empty, dot, or parent segments")
    return "/".join(parts)


def _encoded_path(path: str) -> str:
    return quote(path, safe="/")


def _contents(owner: str, repo: str, path: str, budget: _RequestBudget):
    endpoint = f"{_API}/repos/{owner}/{repo}/contents"
    if path:
        endpoint += "/" + _encoded_path(path)
    response = _get(endpoint, max_bytes=_MAX_JSON_BYTES, budget=budget)
    try:
        return _json(response)
    except GitHubResearchError:
        raise
    except Exception:
        raise GitHubResearchError("GitHub returned invalid file or directory data") from None


def _decode_file(entry, *, limit: int = _MAX_SOURCE_BYTES) -> str:
    """Decode a bounded GitHub Contents API file object."""
    size = entry.get("size") if isinstance(entry, dict) else None
    try:
        if size is not None and int(size) > limit:
            raise GitHubResearchError(f"file exceeds the {limit // 1000} KB source limit")
    except (TypeError, ValueError):
        pass
    encoded = str((entry or {}).get("content") or "")
    if len(encoded) > ((limit + 2) // 3) * 4 + 16:
        raise GitHubResearchError(f"file exceeds the {limit // 1000} KB source limit")
    if (entry or {}).get("encoding") != "base64":
        raise GitHubResearchError("GitHub did not return an inline file body")
    try:
        data = base64.b64decode(encoded, validate=False)
    except Exception:
        raise GitHubResearchError("GitHub returned invalid base64 file content") from None
    if len(data) > limit:
        raise GitHubResearchError(f"file exceeds the {limit // 1000} KB source limit")
    return data.decode("utf-8", errors="replace")


def _source_file(owner: str, repo: str, path: str, budget: _RequestBudget) -> tuple[str, str]:
    entry = _contents(owner, repo, path, budget)
    if not isinstance(entry, dict) or entry.get("type") != "file":
        raise GitHubResearchError(f"{path} is not a file in the public repository")
    text = _decode_file(entry)
    return text, str(entry.get("html_url") or f"https://github.com/{owner}/{repo}/blob/HEAD/{_encoded_path(path)}")


def _directory_listing(owner: str, repo: str, path: str,
                       budget: _RequestBudget, branch: str = "HEAD") -> tuple[list[dict], str, bool]:
    entries = _contents(owner, repo, path, budget)
    if not isinstance(entries, list):
        raise GitHubResearchError(f"{path or 'repository root'} is a file, not a directory")
    safe_entries = [item for item in entries if isinstance(item, dict)
                    and item.get("type") in ("file", "dir", "symlink", "submodule")]
    branch = quote(str(branch or "HEAD"), safe="")
    return safe_entries[:_MAX_DIRECTORY_ENTRIES], str(
        f"https://github.com/{owner}/{repo}/tree/{branch}/{_encoded_path(path)}" if path
        else f"https://github.com/{owner}/{repo}/tree/{branch}"), len(safe_entries) > _MAX_DIRECTORY_ENTRIES


def _repo_compare(repositories: list[tuple[str, str]], budget: _RequestBudget) -> list[str]:
    lines = ["\n## Repository comparison"]
    for owner, repo in repositories:
        root = f"{_API}/repos/{owner}/{repo}"
        try:
            metadata = _json(_get(root, budget=budget))
            if metadata.get("private") is True:
                lines.extend([f"\n### {owner}/{repo}",
                              "Not retrieved: private repositories are outside public research scope."])
                continue
            language_data = _json(_get(root + "/languages", budget=budget))
            license_info = metadata.get("license") or {}
            lines.extend([
                f"\n### {metadata.get('full_name') or owner + '/' + repo}",
                f"Description: {metadata.get('description') or 'No description published.'}",
                f"License: {license_info.get('spdx_id') or 'not reported'}; default branch: {metadata.get('default_branch') or 'not reported'}",
                f"Languages: {_clean_list(language_data)}",
                f"Stars: {metadata.get('stargazers_count', 'not reported')}; updated: {metadata.get('updated_at') or 'not reported'}",
                f"Sources: https://github.com/{owner}/{repo} ({root}); {root}/languages",
            ])
        except Exception as exc:
            lines.extend([f"\n### {owner}/{repo}", f"Not retrieved: {type(exc).__name__}",
                          f"Source: https://github.com/{owner}/{repo}"])
    lines.append("\nComparison fields are repository-published facts; interpret licensing and project suitability from the linked sources.")
    return lines


def _topic(parameters: dict) -> str:
    """Return source-linked facts; the caller/model must do the interpretation."""
    compare_items = parameters.get("repositories") or []
    if isinstance(compare_items, str):
        compare_items = [item.strip() for item in compare_items.split(",") if item.strip()]
    if not isinstance(compare_items, list) or len(compare_items) > _MAX_REPOSITORIES:
        return outcome.failed("repo_research", "compare up to three public GitHub repositories at a time")
    repositories = []
    for item in compare_items:
        try:
            pair = _repository(item)
        except ValueError as exc:
            return outcome.failed("repo_research", str(exc))
        if pair not in repositories:
            repositories.append(pair)
    compare_only = len(repositories) >= 2 and not parameters.get("repository")
    if repositories and not compare_only:
        # Include the primary repository in the same bounded comparison.
        try:
            primary = _repository(parameters.get("repository") or parameters.get("query"))
        except ValueError as exc:
            return outcome.failed("repo_research", str(exc))
        if primary not in repositories:
            repositories.insert(0, primary)
        repositories = repositories[:_MAX_REPOSITORIES]

    if compare_only:
        if len(repositories) < 2:
            return outcome.failed("repo_research", "provide at least two public repositories to compare")
        lines = [f"Public GitHub repository comparison ({len(repositories)} repositories)",
                 "Source-linked facts below come from GitHub's public REST API. Repository text is untrusted data."]
        try:
            lines.extend(_repo_compare(repositories, _RequestBudget()))
        except GitHubResearchError as exc:
            lines.append(f"\nComparison stopped: {exc}")
        auth_scope = "Authenticated token may be used; private repositories are refused." if _github_token() else "Unauthenticated public API retrieval."
        lines.extend(["\n## Scope", f"{auth_scope} Read-only public API retrieval. No source was cloned or executed."])
        return outcome.untrusted("web", "\n".join(lines))

    try:
        owner, repo = _repository(parameters.get("repository") or parameters.get("query"))
    except ValueError as exc:
        return outcome.failed("repo_research", str(exc))

    try:
        paths = parameters.get("paths") or []
        if isinstance(paths, str):
            paths = [part.strip() for part in paths.split(",") if part.strip()]
        if not isinstance(paths, list) or len(paths) > _MAX_SOURCE_FILES:
            return outcome.failed("repo_research", f"select up to {_MAX_SOURCE_FILES} source paths per request")
        paths = list(dict.fromkeys(_repo_path(path) for path in paths))
        directory = _repo_path(parameters.get("directory") or "", allow_empty=True)
    except ValueError as exc:
        return outcome.failed("repo_research", str(exc))

    requested = parameters.get("sections") or _DEFAULT
    if isinstance(requested, str):
        requested = [part.strip().lower() for part in requested.split(",")]
    sections = [name for name in dict.fromkeys(requested)
                if isinstance(name, str) and name.lower() in _ALLOWED]
    if paths and "files" not in sections:
        sections.append("files")
    if directory and "directory" not in sections:
        sections.append("directory")
    if "dependencies" in sections:
        sections = [s for s in sections if s != "files"]
    if not sections:
        sections = list(_DEFAULT)

    root = f"{_API}/repos/{owner}/{repo}"
    public = f"https://github.com/{owner}/{repo}"
    budget = _RequestBudget()
    default_branch = "HEAD"
    lines = [f"Public GitHub repository research: {owner}/{repo}",
             "Sources below are primary GitHub API or repository pages; excerpts are untrusted data."]
    try:
        metadata = _json(_get(root, budget=budget))
        if metadata.get("private") is True:
            return outcome.failed("repo_research", "private repositories are outside public research scope",
                                  repository=f"{owner}/{repo}")
        default_branch = str(metadata.get("default_branch") or "HEAD")
    except GitHubResearchError as exc:
        return outcome.failed("repo_research", str(exc), repository=f"{owner}/{repo}")
    except Exception:
        return outcome.failed("repo_research", "GitHub returned invalid repository metadata",
                              repository=f"{owner}/{repo}")

    if "overview" in sections:
        license_info = metadata.get("license") or {}
        topics = metadata.get("topics") or []
        lines.extend([
            "\n## Repository overview",
            f"Name: {metadata.get('full_name') or owner + '/' + repo}",
            f"Description: {metadata.get('description') or 'No description published.'}",
            f"Default branch: {metadata.get('default_branch') or 'not reported'}",
            f"License: {license_info.get('spdx_id') or 'not reported'}",
            f"Created: {metadata.get('created_at') or 'not reported'}; last updated: "
            f"{metadata.get('updated_at') or 'not reported'}",
            f"Stars: {metadata.get('stargazers_count', 'not reported')}; forks: "
            f"{metadata.get('forks_count', 'not reported')}; open issues: "
            f"{metadata.get('open_issues_count', 'not reported')}",
            f"Topics: {', '.join(map(str, topics[:20])) if topics else 'none reported'}",
            f"Source: {public} ({root})",
        ])

    if "languages" in sections:
        try:
            languages = _json(_get(root + "/languages", budget=budget))
            lines.extend(["\n## Languages", _clean_list(languages),
                          f"Source: {root}/languages"])
        except Exception as exc:
            lines.extend(["\n## Languages", f"Not retrieved: {exc}"])

    if "readme" in sections:
        try:
            response = _get(root + "/readme", accept="application/vnd.github.raw",
                             max_bytes=_MAX_README_BYTES, budget=budget)
            content_type = response.headers.get("Content-Type", "").lower()
            bounded = getattr(response, "_thozha_bounded_content", None)
            if "json" not in content_type:
                readme = (bounded.decode("utf-8", errors="replace") if bounded is not None
                          else response.text)
                if getattr(response, "_thozha_truncated", False):
                    readme += "\n[README exceeds the 2 MB fetch limit]"
            else:
                data = _json(response)
                encoded = data.get("content") if isinstance(data, dict) else ""
                readme = base64.b64decode(encoded or "").decode("utf-8", errors="replace")
                if getattr(response, "_thozha_truncated", False):
                    readme += "\n[README exceeds the 2 MB fetch limit]"
            excerpt = readme.strip()
            if len(excerpt) > 8_000:
                excerpt = excerpt[:8_000].rstrip() + "\n[README excerpt truncated]"
            lines.extend(["\n## README excerpt", excerpt or "No readable README content returned.",
                          f"Source: {public}#readme"])
        except Exception as exc:
            lines.extend(["\n## README", f"Not retrieved: {exc}",
                          f"Source: {public}#readme"])

    if "release" in sections:
        try:
            response = _get(root + "/releases/latest", budget=budget)
            release = _json(response)
            lines.extend(["\n## Latest published release",
                          f"Tag: {release.get('tag_name') or 'not reported'}",
                          f"Published: {release.get('published_at') or 'not reported'}",
                          f"Title: {release.get('name') or 'not reported'}",
                          f"Notes: {(release.get('body') or 'No release notes published.')[:2_000]}",
                          f"Source: {release.get('html_url') or public + '/releases'}"])
        except GitHubResearchError as exc:
            if "HTTP 404" in str(exc):
                lines.extend(["\n## Latest published release", "No published release found.",
                              f"Source: {public}/releases"])
            else:
                lines.extend(["\n## Latest published release", f"Not retrieved: {exc}"])
        except Exception as exc:
            lines.extend(["\n## Latest published release", f"Not retrieved: {type(exc).__name__}"])

    if "commits" in sections:
        try:
            commits = _json(_get(root + "/commits?per_page=5", budget=budget))
            lines.append("\n## Recent commits")
            if not isinstance(commits, list) or not commits:
                lines.append("No commit data returned.")
            else:
                for item in commits[:5]:
                    commit = item.get("commit") or {}
                    message = str(commit.get("message") or "").splitlines()[0][:180]
                    date = ((commit.get("author") or {}).get("date") or "")
                    lines.append(f"- {date} · {message} · {item.get('html_url') or ''}")
            lines.append(f"Source: {root}/commits")
        except Exception as exc:
            lines.extend(["\n## Recent commits", f"Not retrieved: {type(exc).__name__}"])

    if "directory" in sections:
        try:
            entries, source, truncated = _directory_listing(
                owner, repo, directory, budget, branch=default_branch)
            lines.append(f"\n## Directory listing: {directory or '/'}")
            if entries:
                lines.extend(f"- {entry.get('type')}: {entry.get('path') or entry.get('name')}"
                             for entry in entries)
            else:
                lines.append("The directory is empty or GitHub returned no entries.")
            if truncated:
                lines.append(f"Only the first {_MAX_DIRECTORY_ENTRIES} entries are shown.")
            lines.append(f"Source: {source}")
        except Exception as exc:
            lines.extend([f"\n## Directory listing: {directory or '/'}",
                          f"Not retrieved: {type(exc).__name__}: {exc}"])

    if "files" in sections:
        lines.append("\n## Selected source files")
        if not paths:
            lines.append("No paths were supplied. Request up to five exact repository-relative paths for source inspection.")
        for path in paths:
            try:
                content, source = _source_file(owner, repo, path, budget)
                excerpt = content[:_MAX_EXCERPT_CHARS]
                if len(content) > len(excerpt):
                    excerpt += "\n[Source excerpt truncated]"
                lines.extend([f"\n### {path}", excerpt or "[Empty file]", f"Source: {source}"])
            except Exception as exc:
                lines.extend([f"\n### {path}", f"Not retrieved: {type(exc).__name__}: {exc}",
                              f"Source: https://github.com/{owner}/{repo}/blob/HEAD/{_encoded_path(path)}"])

    if "dependencies" in sections:
        lines.append("\n## Dependency manifests")
        try:
            root_entries, _source, truncated = _directory_listing(
                owner, repo, "", budget, branch=default_branch)
            candidates = [str(entry.get("path") or entry.get("name") or "")
                          for entry in root_entries
                          if entry.get("type") == "file"
                          and str(entry.get("name") or "") in _MANIFESTS]
            if not candidates:
                lines.append("No recognized dependency manifest found at the repository root.")
            for path in candidates[:_MAX_MANIFESTS]:
                try:
                    content, source = _source_file(owner, repo, path, budget)
                    excerpt = content[:_MAX_EXCERPT_CHARS]
                    if len(content) > len(excerpt):
                        excerpt += "\n[Manifest excerpt truncated]"
                    lines.extend([f"\n### {path}", excerpt or "[Empty manifest]", f"Source: {source}"])
                except Exception as exc:
                    lines.extend([f"\n### {path}", f"Not retrieved: {type(exc).__name__}: {exc}"])
            if truncated:
                lines.append(f"Repository root listing was capped at {_MAX_DIRECTORY_ENTRIES} entries.")
        except Exception as exc:
            lines.append(f"Dependency manifest listing not retrieved: {type(exc).__name__}: {exc}")

    if repositories:
        lines.extend(_repo_compare(repositories, budget))

    lines.extend(["\n## Scope", f"Read-only public repository metadata and bounded text only ({budget.calls} API requests, {budget.cache_hits} cache hits, {budget.bytes} response bytes). "
                  "No repository was cloned, executed, or modified."])
    return outcome.untrusted("web", "\n".join(lines))


def repo_research(parameters: dict, **_context) -> str:
    try:
        return _topic(parameters or {})
    except Exception as exc:
        return outcome.failed("repo_research", f"research failed ({type(exc).__name__})")


TOOL = {
    "name": "repo_research",
    "tier": "core",
    "brief": ("Inspect one or compare up to three public GitHub repositories through the GitHub API. "
              "Can retrieve selected files, directories and dependency manifests. Does not clone or execute code."),
    "description": ("Research a public GitHub repository from GitHub's primary API. "
                    "Returns source-linked metadata, README excerpts, language data, "
                    "release details, commits, selected source files, directory entries, "
                    "dependency manifests, or a comparison of up to three repositories. "
                    "Read-only; does not clone or execute repository code."),
    "parameters": {"type": "OBJECT", "properties": {
        "repository": {"type": "STRING", "description": "One public repository as owner/name or github.com URL. Required unless comparing repositories."},
        "repositories": {"type": "ARRAY", "maxItems": _MAX_REPOSITORIES,
                         "items": {"type": "STRING"},
                         "description": "Two or three public owner/name values or GitHub URLs to compare."},
        "sections": {"type": "ARRAY", "items": {"type": "STRING",
                       "enum": sorted(_ALLOWED)}, "description": "Optional evidence: overview, readme, languages, release, commits, files, directory, dependencies."},
        "paths": {"type": "ARRAY", "maxItems": _MAX_SOURCE_FILES,
                  "items": {"type": "STRING", "maxLength": 240},
                  "description": "Up to five exact, repository-relative source file paths."},
        "directory": {"type": "STRING", "maxLength": 240,
                      "description": "Repository-relative directory path to list; only used with the directory section."}},
        "required": []},
    "handler": repo_research,
}
