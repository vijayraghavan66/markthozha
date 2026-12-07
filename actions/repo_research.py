"""Read-only, evidence-bearing research for public GitHub repositories.

This action uses GitHub's public REST API without a token. It is intended to
give the assistant primary-source facts and README material to analyze, not to
run repository code or clone arbitrary projects.
"""
from __future__ import annotations

import base64
import json
import re
from urllib.parse import urlparse

from core import outcome

_API = "https://api.github.com"
_UA = "Mark-Thozha-Repository-Research/1.0"
_OWNER_RE = re.compile(r"^[A-Za-z0-9_.-]{1,100}$")
_REPO_RE = re.compile(r"^[A-Za-z0-9_.-]{1,100}$")
_ALLOWED = {"overview", "readme", "languages", "release", "commits"}
_DEFAULT = ("overview", "readme", "languages", "release")
_MAX_README_BYTES = 2_000_000


class GitHubResearchError(RuntimeError):
    pass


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
         max_bytes: int = 0):
    import requests

    try:
        response = requests.get(
            url,
            headers={"Accept": accept, "X-GitHub-Api-Version": "2022-11-28",
                     "User-Agent": _UA},
            timeout=(3.0, 10.0),
            allow_redirects=False,
            stream=bool(max_bytes),
        )
    except Exception as exc:
        raise GitHubResearchError(f"GitHub request failed ({type(exc).__name__})") from None
    if 300 <= response.status_code < 400:
        raise GitHubResearchError("GitHub redirected this repository; retry with its current URL")
    if response.status_code == 403 and response.headers.get("X-RateLimit-Remaining") == "0":
        raise GitHubResearchError("GitHub's unauthenticated API rate limit is exhausted")
    if response.status_code >= 400:
        raise GitHubResearchError(f"GitHub returned HTTP {response.status_code}")
    if max_bytes:
        try:
            declared = int(response.headers.get("Content-Length") or 0)
        except (TypeError, ValueError):
            declared = 0
        if declared > max_bytes:
            response.close()
            raise GitHubResearchError("GitHub README exceeds the 2 MB research limit")
        chunks, size, truncated = [], 0, False
        try:
            for chunk in response.iter_content(chunk_size=65536):
                if not chunk:
                    continue
                remaining = max_bytes - size
                if len(chunk) > remaining:
                    chunks.append(chunk[:remaining])
                    size += remaining
                    truncated = True
                    break
                chunks.append(chunk)
                size += len(chunk)
                if size >= max_bytes:
                    truncated = True
                    break
        finally:
            response.close()
        response._thozha_bounded_content = b"".join(chunks)
        response._thozha_truncated = truncated
    return response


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


def _topic(parameters: dict) -> str:
    """Return source-linked facts; the caller/model must do the interpretation."""
    try:
        owner, repo = _repository(parameters.get("repository") or parameters.get("query"))
    except ValueError as exc:
        return outcome.failed("repo_research", str(exc))

    requested = parameters.get("sections") or _DEFAULT
    if isinstance(requested, str):
        requested = [part.strip().lower() for part in requested.split(",")]
    sections = [name for name in dict.fromkeys(requested)
                if isinstance(name, str) and name.lower() in _ALLOWED]
    if not sections:
        sections = list(_DEFAULT)

    root = f"{_API}/repos/{owner}/{repo}"
    public = f"https://github.com/{owner}/{repo}"
    lines = [f"Public GitHub repository research: {owner}/{repo}",
             "Sources below are primary GitHub API or repository pages; excerpts are untrusted data."]
    try:
        metadata = _get(root).json()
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
            languages = _get(root + "/languages").json()
            lines.extend(["\n## Languages", _clean_list(languages),
                          f"Source: {root}/languages"])
        except Exception as exc:
            lines.extend(["\n## Languages", f"Not retrieved: {exc}"])

    if "readme" in sections:
        try:
            readme = _readme(root + "/readme")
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
            response = _get(root + "/releases/latest")
            release = response.json()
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
            commits = _get(root + "/commits?per_page=5").json()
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

    lines.extend(["\n## Scope", "Read-only public repository metadata and text only. "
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
    "brief": ("Inspect a public GitHub repository through the GitHub API. Use for a supplied "
              "repository URL or a clear owner/name; returns linked metadata, README, releases, "
              "languages and commits. Does not clone or execute code."),
    "description": ("Research a public GitHub repository from GitHub's primary API. "
                    "Returns source-linked metadata, README excerpts, language data, "
                    "release details, and/or recent commits. Read-only; does not clone "
                    "or execute repository code. Choose sections from overview, readme, "
                    "languages, release, commits."),
    "parameters": {"type": "OBJECT", "properties": {
        "repository": {"type": "STRING", "description": "owner/name or github.com repository URL"},
        "sections": {"type": "ARRAY", "items": {"type": "STRING",
                       "enum": sorted(_ALLOWED)}, "description": "Optional evidence sections"}},
        "required": ["repository"]},
    "handler": repo_research,
}
