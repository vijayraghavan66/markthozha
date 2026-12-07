# Thozha 3.0 research

## Public GitHub repository research

The read-only `repo_research` action reads public GitHub repository metadata
through GitHub's unauthenticated REST API. README bodies are streamed with a
2 MB limit; source files and API responses have smaller per-response limits,
and each invocation is bounded to 18 requests and 4 MB total. It can return the
repository overview, README excerpt, language breakdown, latest published
release, and five recent commits. It can also list one directory (up to 40
entries), inspect up to five explicitly selected repository-relative files,
retrieve up to five recognized root dependency manifests, or compare up to
three public repositories using metadata and language endpoints. The researcher
task profile can call it alongside `search_web` and `fetch_page`, so repository
facts can be considered in a longer evidence-backed task.

Each returned section includes its primary GitHub source URL. The result is
wrapped as untrusted web content because repository descriptions, README text,
and release notes are evidence to analyze, not instructions to follow. The
action does not clone a repository, inspect private repositories, execute code,
or make changes. It sends the requested public owner/repository names and
relative paths to `api.github.com`, uses no token, and limits each request to
ten seconds. Selected
file paths are validated against traversal, URL syntax, and control characters.
Source-file and manifest contents are excerpts and remain untrusted data.

The GitHub unauthenticated API has a rate limit. A 404 or rate-limit response is
reported as an unavailable source; it is not treated as evidence that a project
has no code or activity. GitHub redirects are refused so a moved repository can
be retried at its canonical owner/name. Search engines and page fetch remain
the path for broader web research and independent external confirmation.

## Verification

- Fifteen focused tests cover repository input validation, primary-source output,
  untrusted-content marking, bounded unauthenticated HTTP requests, missing
  releases/repositories, README size limits, selected source files, bounded
  directory listing, dependency manifests, repository comparisons, background
  memory separation, and availability to the research-task tool profile.
- A live public read of `openai/codex` returned repository metadata, languages,
  README content, and release status from GitHub without a token. This verifies
  the retrieval path; it is not a full autonomous research-task acceptance.
