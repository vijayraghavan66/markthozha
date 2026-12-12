import sys
import hashlib
import json
import re
import shutil
import threading
import time
from pathlib import Path


def get_base_dir():
    if getattr(sys, "frozen", False):
        return Path(sys.executable).parent
    return Path(__file__).resolve().parent.parent


BASE_DIR         = get_base_dir()
API_CONFIG_PATH  = BASE_DIR / "config" / "api_keys.json"
PROJECTS_DIR     = Path.home() / "Desktop" / "JarvisProjects"
# Model choice, timeout and fallback ladder all live in core/gemini.py.
from core import gemini

MODEL_PLANNER    = gemini.SMART
MODEL_WRITER     = gemini.SMART

def _get_api_key() -> str:
    with open(API_CONFIG_PATH, "r", encoding="utf-8") as f:
        return json.load(f)["gemini_api_key"]


def _coding_provider() -> str:
    """The service chosen under ENGINE & PROVIDERS → CODING, or ''."""
    try:
        from memory.config_manager import get_coding_provider
        return get_coding_provider()
    except Exception:
        return ""


def _get_model(model_name: str = gemini.SMART):
    """Planning and writing whole files — the reasoning tier, and a long
    deadline because the answer is a source file rather than a sentence.

    A coding model chosen in the panel is tried first, with the Gemini ladder
    behind it. Its deadline is longer still: a reasoning model thinks before
    it writes, and a whole file from one routinely takes past a minute."""
    provider = _coding_provider()

    class _W:
        def generate_content(self, contents):
            resp = gemini.call(contents, tier=model_name,
                               timeout_ms=180000 if provider else 60000,
                               provider=provider)
            if resp is None:
                raise RuntimeError("every model on the ladder failed")
            return resp

    return _W()


def _strip_fences(text: str) -> str:
    # A reasoning model's thinking, when a server passes it through inline.
    # Saved to disk it is a syntax error on line one of every file.
    text = re.sub(r"(?is)<think(?:ing)?>.*?</think(?:ing)?>", "", text or "")
    text = text.strip()
    text = re.sub(r"^```[a-zA-Z]*\r?\n?", "", text)
    text = re.sub(r"\r?\n?```\s*$", "", text)
    return text.strip()


def _is_rate_limit(error: Exception) -> bool:
    msg = str(error).lower()
    return "429" in msg or "quota" in msg or "resource_exhausted" in msg


class RateLimitError(Exception):
    pass


def _plan_project(description: str, language: str) -> dict:
    model = _get_model(MODEL_PLANNER)

    prompt = f"""You are a senior software architect. Create a minimal, complete file plan for this project.

Language: {language}
Description: {description}

Return ONLY valid JSON — no markdown, no explanation:
{{
  "project_name": "snake_case_name",
  "entry_point": "main.py",
  "files": [
    {{
      "path": "main.py",
      "description": "Entry point — what it does and which modules it imports",
      "imports": ["utils.helpers", "core.engine"]
    }},
    {{
      "path": "utils/helpers.py",
      "description": "Helper utilities — what functions it exposes",
      "imports": []
    }}
  ],
  "run_command": "python main.py",
  "dependencies": ["requests"]
}}

Critical rules:
1. List files in DEPENDENCY ORDER — files with no imports come first, entry point comes last.
2. The "imports" field must list every other project module this file imports (dot-notation, e.g. "utils.helpers").
3. Keep it minimal — only files truly needed.
4. Entry point must be in the files list.
5. Use relative paths only (e.g. "utils/helpers.py", not absolute paths).
6. Standard library modules (os, sys, json, etc.) do NOT go in "dependencies".

JSON:"""

    try:
        response = model.generate_content(prompt)
        raw = _strip_fences(response.text)
        return json.loads(raw)
    except json.JSONDecodeError as e:
        raise ValueError(f"Planner returned invalid JSON: {e}\nRaw: {response.text[:300]}")
    except Exception as e:
        if _is_rate_limit(e):
            raise RateLimitError(str(e))
        raise

def _write_file(
    file_info: dict,
    project_description: str,
    all_files: list[dict],
    language: str,
    project_dir: Path,
    already_written: dict[str, str],
) -> str:
    model = _get_model(MODEL_WRITER)

    file_path = file_info["path"]
    file_desc = file_info.get("description", "")
    file_imports = file_info.get("imports", [])

    file_list = "\n".join(
        f"  [{i+1}] {f['path']}: {f.get('description', '')}"
        for i, f in enumerate(all_files)
    )

    dependency_context = ""
    for dep_dotted in file_imports:
        dep_path = dep_dotted.replace(".", "/") + ".py"
        if dep_path in already_written:
            code_snippet = already_written[dep_path][:2000]
            dependency_context += f"\n\n--- {dep_path} (you must import from this) ---\n{code_snippet}"

    lang_rules = ""
    if language.lower() == "python":
        lang_rules = """
Python-specific rules:
- Use type hints for all function signatures.
- Add docstrings for all public functions and classes.
- Use if __name__ == "__main__": guard in the entry point.
- For relative imports within the project, use: from utils.helpers import foo  (match the project structure exactly).
- Do NOT use implicit relative imports (from . import ...) unless it's a proper package with __init__.py.
- If this is a package subdirectory, create __init__.py files where needed."""
    elif language.lower() in ("javascript", "typescript", "js", "ts"):
        lang_rules = """
JS/TS-specific rules:
- Use ES modules (import/export), not CommonJS (require).
- Add JSDoc comments for all exported functions.
- Handle promise rejections with try/catch in async functions."""

    prompt = f"""You are a senior {language} developer writing production-quality code for a real project.

Project goal: {project_description}

Complete project file structure (in dependency order):
{file_list}

{f"Dependencies this file must import from other project files:{dependency_context}" if dependency_context else ""}

Your task: Write the complete, working code for: {file_path}
Purpose of this file: {file_desc}
{f"This file imports from: {', '.join(file_imports)}" if file_imports else "This file has no project-internal imports."}

{lang_rules}

General rules:
- Output ONLY raw code. Absolutely no explanation, no markdown, no triple backticks.
- Write COMPLETE, RUNNABLE code — no placeholders, no "# TODO", no "pass" stubs.
- Every import must either be from the standard library, listed dependencies, or the project files shown above.
- Match import paths EXACTLY to the file paths in the project structure (e.g. if file is "utils/helpers.py", import as "from utils.helpers import ...").
- Use proper error handling (try/except) where I/O or network calls are made.
- The code must work correctly when the project entry point is run from the project root directory.

Code for {file_path}:"""

    try:
        response = model.generate_content(prompt)
        code = _strip_fences(response.text)

        full_path = project_dir / file_path
        full_path.parent.mkdir(parents=True, exist_ok=True)
        full_path.write_text(code, encoding="utf-8")

        print(f"[DevAgent] ✅ Written: {file_path} ({len(code)} chars)")
        return code

    except Exception as e:
        if _is_rate_limit(e):
            raise RateLimitError(str(e))
        raise

def _build_project(
    description: str,
    language: str,
    project_name: str,
    timeout: int,
    speak=None,
    player=None,
) -> str:

    def log(msg: str):
        _log(player, msg)

    provider = _coding_provider()
    log(f"Coding with {provider.partition('@')[2] or provider}, Gemini as backup."
        if provider else "Coding with the background-request models.")
    _update("planning")
    log("Planning project structure...")
    try:
        plan = _plan_project(description, language)
    except RateLimitError:
        msg = "Rate limit reached, sir. Please try again in a moment."
        if speak: speak(msg)
        return msg
    except ValueError as e:
        msg = f"Planning failed: {e}"
        if speak: speak(msg)
        return msg

    proj_name    = project_name or plan.get("project_name", "jarvis_project")
    proj_name    = re.sub(r"[^\w\-]", "_", proj_name)
    project_dir  = PROJECTS_DIR / proj_name
    try:
        approved_root = PROJECTS_DIR.resolve()
        if project_dir.is_symlink() or project_dir.parent.resolve() != approved_root:
            return "Project refused: the destination is not a direct project folder."
        if project_dir.exists():
            if not project_dir.is_dir() or next(project_dir.iterdir(), None) is not None:
                return (f"Project folder '{proj_name}' already contains files. "
                        "Use improve mode to change an existing project.")
        else:
            project_dir.mkdir(parents=True, exist_ok=False)
    except OSError:
        return "Project refused: the new project folder could not be created safely."

    raw_files    = plan.get("files", [])
    files        = []
    seen_paths   = set()
    for info in raw_files if isinstance(raw_files, list) else []:
        if not isinstance(info, dict):
            continue
        safe_path = _safe_rel(project_dir, info.get("path", ""))
        if not safe_path or safe_path in seen_paths:
            log("Skipped an invalid or duplicate project path.")
            continue
        safe_info = dict(info)
        safe_info["path"] = safe_path
        files.append(safe_info)
        seen_paths.add(safe_path)
    if not files:
        return "Planning failed: there were no safe project file paths to create."
    entry_point  = _safe_rel(project_dir, plan.get("entry_point", "main.py")) or files[-1]["path"]
    dependencies = plan.get("dependencies", [])

    log(f"Project: {proj_name} | Files: {len(files)} | Entry: {entry_point}")
    with _state_lock:
        if _JOB:
            _JOB["folder"] = proj_name
            _JOB["path"] = str(project_dir)
            _JOB["summary"] = (f"New {language} project '{proj_name}': "
                               f"{len(files)} files; generated files remain unexecuted.")
            _JOB["files"] = {f.get("path", ""): {"action": "create", "state": "waiting",
                                                 "what": str(f.get("description", ""))}
                             for f in files if f.get("path")}
    _update("writing")

    def _dep_sort_key(fi: dict) -> int:
        return len(fi.get("imports", []))

    sorted_files = sorted(files, key=_dep_sort_key)

    file_codes: dict[str, str] = {}

    for file_info in sorted_files:
        file_path = file_info.get("path", "")
        if not file_path:
            continue

        _update(file=file_path, file_state="writing")
        log(f"Writing {file_path}...")
        for attempt in range(2):
            try:
                code = _write_file(
                    file_info=file_info,
                    project_description=description,
                    all_files=files,
                    language=language,
                    project_dir=project_dir,
                    already_written=file_codes,
                )
                file_codes[file_path] = code
                _update(file=file_path, file_state="done")
                time.sleep(0.4)
                break
            except RateLimitError:
                if attempt == 0:
                    log("Rate limit — waiting 20s...")
                    time.sleep(20)
                else:
                    _update(file=file_path, file_state="failed")
                    log(f"Rate limit retry failed for {file_path}, skipping.")
            except Exception as e:
                _update(file=file_path, file_state="failed")
                log(f"Failed to write {file_path}: {e}")
                break

    if not file_codes:
        msg = "I could not write any project files, sir."
        if speak: speak(msg)
        return msg

    _update("checking")
    log("Checking source syntax without executing generated code.")
    syntax_issues = []
    for rel, code in file_codes.items():
        issue = _syntax_error(rel, code)
        if issue:
            syntax_issues.append(f"{rel}: {issue}")
            _update(file=rel, file_state="failed")

    requested_dependencies = (
        [str(dep) for dep in dependencies if str(dep).strip()]
        if isinstance(dependencies, list) else []
    )
    dependency_note = (
        " Dependencies were recorded but not installed: "
        + ", ".join(requested_dependencies[:20]) + "."
        if requested_dependencies else ""
    )
    if syntax_issues:
        msg = (f"Project '{proj_name}' was created at {project_dir}, but static syntax "
               f"checks found issues: {'; '.join(syntax_issues[:5])}. "
               "No project code was executed and no dependencies were installed."
               + dependency_note)
        _update("finished with problems")
    else:
        msg = (f"Project '{proj_name}' was created with {len(file_codes)} files at "
               f"{project_dir}. Python and JSON syntax checks passed where applicable. "
               "No project code was executed and no dependencies were installed."
               + dependency_note)
        _update("done")
    preview_url = _start_static_preview(project_dir, player)
    if preview_url:
        msg += f" Static preview: {preview_url}"
    if speak:
        speak(msg[:900])
    return msg


def _codex_project_name(project_name: str, description: str) -> str:
    """Choose a safe directory name without asking the model to name a path."""
    seed = project_name or description
    value = re.sub(r"[^a-zA-Z0-9]+", "_", str(seed or "").strip()).strip("_").lower()
    return value[:48].strip("_") or "new_project"


def _start_static_preview(project_dir: Path, player=None) -> str:
    """Start a loopback-only file server; never execute project source."""
    if not (project_dir / "index.html").is_file():
        return ""
    try:
        from core.preview_server import start_static_preview
        info = start_static_preview(project_dir, approved_root=PROJECTS_DIR)
    except Exception as e:
        _log(player, f"Static preview unavailable ({type(e).__name__}).")
        return ""
    _log(player, f"Static preview ready at {info.url}")
    return info.url


def _verify_browser_artifact(site_dir: Path, player=None) -> dict:
    """Run independent, bounded browser smoke checks against a static export."""
    try:
        from core.browser_acceptance import verify_static_site
        result = verify_static_site(
            site_dir, timeout_seconds=45,
            cancel_event=_JOB_CANCEL_EVENT,
        )
        detail = {
            "status": result.status,
            "passed": result.passed,
            "summary": result.summary,
            "report_path": result.report_path,
            "screenshots": list(result.screenshots),
            "checks": result.checks,
        }
        _log(player, ("Browser smoke acceptance passed in an isolated headless context."
                      if result.passed else f"Browser smoke acceptance {result.status}: {result.summary}"))
        return detail
    except Exception as exc:
        detail = {"status": "unavailable", "passed": False,
                  "summary": f"Browser acceptance could not run ({type(exc).__name__})."}
        _log(player, detail["summary"])
        return detail


def _preferred_preview_dir(project_dir: Path) -> Path:
    """Prefer the latest verified build artifact when a project has one."""
    project_dir = Path(project_dir)
    builds = project_dir / ".thozha-build"
    if builds.is_symlink() or not builds.is_dir():
        return project_dir
    candidates = []
    try:
        for path in builds.iterdir():
            if path.is_symlink() or not path.is_dir():
                continue
            index = path / "index.html"
            if index.is_symlink() or not index.is_file():
                continue
            candidates.append(path)
    except OSError:
        return project_dir
    if not candidates:
        return project_dir
    try:
        return max(candidates, key=lambda path: path.stat().st_mtime)
    except OSError:
        return project_dir


def _build_project_with_codex(description: str, project_name: str, timeout: int,
                              player=None, *, resume: bool = False) -> str:
    """Build a new project directly in an approved, empty Codex workspace."""
    from core.codex_workspace import (CodexWorkspaceCancelled, CodexWorkspaceError,
                                      CodexWorkspaceTimeout, build_project)

    name = _codex_project_name(project_name, description)
    project_dir = PROJECTS_DIR / name
    _update("resuming" if resume else "planning",
            summary=("Codex CLI is resuming the saved project workspace."
                     if resume else "Codex CLI is preparing a new project workspace."))
    _log(player, ("Codex is resuming the saved project workspace…" if resume else
                  "Codex is preparing a new project workspace…"))

    def progress(message: str) -> None:
        if message.startswith("Codex is planning"):
            _update("planning")
        elif message.startswith("Codex finished"):
            _update("checking")
        elif message.startswith("Codex is still working"):
            _update(progress_message=message)
        else:
            _update("writing")
        _log(player, message)

    try:
        from memory.config_manager import get_provider_config
        codex_model = str(get_provider_config("codex_cli").get("model") or "")
    except Exception:
        codex_model = ""
    try:
        result = build_project(
            project_dir, description, approved=True, approved_root=PROJECTS_DIR,
            model=codex_model, timeout_seconds=timeout, cancel_event=_JOB_CANCEL_EVENT,
            progress=progress, resume=resume,
        )
    except (CodexWorkspaceCancelled, CodexWorkspaceTimeout, CodexWorkspaceError) as exc:
        partial_files = tuple(getattr(exc, "partial_files", ()) or ())
        for rel in partial_files:
            with _state_lock:
                if _JOB:
                    _JOB["files"][rel] = {
                        "action": "preserved", "state": "partial",
                        "what": "Intermediate output preserved; not verified",
                    }
        resume_available = bool(getattr(exc, "resume_available", False))
        if isinstance(exc, CodexWorkspaceCancelled) or _JOB_CANCEL_EVENT.is_set():
            status = "cancelled"
            summary = (f"Codex was cancelled; {len(partial_files)} partial file(s) were preserved. "
                       + ("One explicit resume attempt is available." if resume_available else
                          "No resume attempt remains."))
        elif isinstance(exc, CodexWorkspaceTimeout):
            status = "resumable" if resume_available else "failed"
            deadline = "inactivity" if exc.deadline == "inactivity" else "overall"
            summary = (f"Codex hit the {deadline} deadline after {exc.elapsed_seconds:.0f}s; "
                       f"{len(partial_files)} partial file(s) were preserved. "
                       + ("One explicit resume attempt is available." if resume_available else
                          "The bounded resume attempt was already used."))
        else:
            status = "resumable" if resume_available else "failed"
            summary = (f"Codex could not complete this run ({type(exc).__name__}); "
                       f"{len(partial_files)} partial file(s) were preserved. "
                       + ("One explicit resume attempt is available." if resume_available else
                          "No resume attempt remains."))
        _update(status, summary=summary, result=summary,
                partial_files=list(partial_files), resume_available=resume_available,
                checkpoint=getattr(exc, "state_path", ""))
        _log(player, summary)
        return summary
    with _state_lock:
        if _JOB:
            _JOB["files"] = {
                rel: {"action": "create", "state": "done",
                      "what": "Created in the restricted Codex workspace"}
                for rel in result.files
            }
            _JOB["summary"] = f"Created {len(result.files)} project files."
    _log(player, f"Codex created {len(result.files)} files in {result.elapsed_seconds:.0f}s.")
    created_note = (f"Created '{name}' with {len(result.files)} files in the restricted Codex "
                    f"workspace. Saved to: {project_dir}. Candidate dependencies and package scripts "
                    "were not run on the host.")

    # Executable projects receive a separate verifier turn over a staged copy.
    # Only fixed profile commands run inside Codex's workspace-only sandbox,
    # with network disabled. Missing tests or toolchains leave source unverified.
    python_files = [rel for rel in result.files if rel.lower().endswith(".py")]
    node_test_files = [rel for rel in result.files if rel.lower().endswith((".js", ".mjs", ".cjs"))
                       and (Path(rel).name.startswith("test_") or ".test." in Path(rel).name
                            or Path(rel).parts[0].lower() in ("test", "tests"))]
    typescript_files = [rel for rel in result.files if rel.lower().endswith((".ts", ".tsx"))]
    has_tsconfig = "tsconfig.json" in result.files
    is_react_vite = ("index.html" in result.files and "src/main.tsx" in result.files
                     and any(rel.lower().endswith(".tsx") for rel in result.files))
    verify_profile = ("python_pytest" if python_files else
                      "react_vite_build" if is_react_vite else
                      "node_test" if node_test_files else
                      "typescript_check" if typescript_files and has_tsconfig else "")
    preview_url = ""
    if verify_profile:
        check_label = {"python_pytest": "candidate-authored Python pytest tests",
                       "node_test": "candidate-authored Node.js tests",
                       "typescript_check": "TypeScript no-emit compiler",
                       "react_vite_build": "React/Vite production build and TypeScript check"}[verify_profile]
        _update("verifying", summary=f"Project files were written; {check_label} are running in an isolated workspace.")
        _log(player, f"Starting {check_label} in a fresh restricted workspace…")
        try:
            from core.codex_verifier import verify_candidate
            verification = verify_candidate(
                project_dir, verify_profile, approved=True, approved_root=PROJECTS_DIR,
                model=codex_model, timeout_seconds=min(max(timeout, 30), 240),
                cancel_event=_JOB_CANCEL_EVENT,
                progress=lambda msg: _log(player, msg),
            )
            detail = {
                "status": "passed" if verification.passed else "failed",
                "command": verification.command,
                "exit_code": verification.exit_code,
                "source_sha256": verification.source_sha256,
                "elapsed_seconds": round(verification.elapsed_seconds, 2),
                "summary": verification.summary,
                "files": verification.files,
                "artifact_dir": verification.artifact_dir,
                "artifacts": list(verification.artifacts),
                "tests_run": verification.tests_run,
                "tests_passed": verification.tests_passed,
                "test_origin": verification.test_origin,
            }
        except Exception as exc:
            detail = {"status": "cancelled" if _JOB_CANCEL_EVENT.is_set() else "unavailable",
                      "summary": str(exc)[:240]}
        _update(verification=detail)
        if detail["status"] == "cancelled":
            _update("cancelled", summary="Independent verification was cancelled; the generated project remains unverified.")
            return created_note + " Independent verification was cancelled; this project remains unverified."
        if detail["status"] == "passed":
            final_status = ("built" if verify_profile == "react_vite_build" else
                            "compiled" if verify_profile == "typescript_check" else "tested")
            if verify_profile in ("python_pytest", "node_test"):
                verification_summary = (f"Candidate-authored {check_label} passed ({verification.tests_passed}/"
                                        f"{verification.tests_run}); requested behavior remains unverified without "
                                        "a separate acceptance specification.")
            else:
                verification_summary = f"{check_label} passed in Codex's network-disabled workspace sandbox."
            _update(final_status, summary=verification_summary)
            _log(player, f"{check_label.capitalize()} passed in {detail['elapsed_seconds']:.1f}s; source hash stayed unchanged.")
            if verify_profile == "typescript_check":
                claim = " TypeScript type-check passed; no application build or runtime test was performed."
            elif verify_profile in ("python_pytest", "node_test"):
                claim = (f" Candidate-authored tests passed ({verification.tests_passed}/{verification.tests_run}) "
                         "in the restricted workspace. This confirms those tests ran, but does not independently "
                         "verify the requested behavior.")
            elif verify_profile == "react_vite_build":
                artifact_dir = str(detail.get("artifact_dir") or "")
                site_dir = project_dir / artifact_dir if artifact_dir else Path()
                browser = (_verify_browser_artifact(site_dir, player)
                           if artifact_dir and (site_dir / "index.html").is_file() else
                           {"status": "unavailable", "passed": False,
                            "summary": "The verified build artifact has no index.html."})
                detail["browser_acceptance"] = browser
                _update(verification=detail)
                preview_url = (_start_static_preview(site_dir, player)
                               if artifact_dir and browser["status"] != "cancelled" else "")
                claim = (f" The pinned offline React/Vite production build and TypeScript check passed "
                         f"in {detail['elapsed_seconds']:.1f}s in the network-disabled Codex sandbox. "
                         + ("Headless browser smoke acceptance also passed; "
                            if browser["passed"] else
                            f"Browser behavior remains unverified ({browser['summary']}). "))
            else:
                preview_url = _start_static_preview(project_dir, player)
                claim = (f" Independent {check_label} passed in {detail['elapsed_seconds']:.1f}s "
                         "in Codex's network-disabled workspace sandbox.")
            preview_note = f" Static preview: {preview_url}." if preview_url else ""
            artifact_note = (f" Build artifacts: {detail['artifact_dir']}."
                             if detail.get("artifact_dir") else "")
            return (created_note + claim + artifact_note
                    + f" Source SHA-256: {detail['source_sha256']}." + preview_note)
        _update("unverified", summary="Files were created, but independent executable verification did not pass.")
        _log(player, f"Independent verification did not pass: {detail['summary']}")
        if verify_profile != "react_vite_build":
            preview_url = _start_static_preview(project_dir, player)
        preview_note = f" Static preview: {preview_url}." if preview_url else ""
        return (created_note + f" Independent verification did not pass: {detail['summary']} "
                "This project is not marked verified." + preview_note)

    preview_url = _start_static_preview(project_dir, player)
    preview_note = f" Static preview: {preview_url}." if preview_url else ""
    if python_files:
        _update("unverified", summary="Python source was written; pytest tests are required for independent verification.")
        return (created_note + " Python source remains unverified because no pytest test files were included." +
                preview_note)
    if node_test_files:
        _update("unverified", summary="Node tests were generated but no supported verification profile was selected.")
        return created_note + " Node.js tests remain unverified."
    if typescript_files:
        _update("unverified", summary="TypeScript source was written; a tsconfig.json is required for a no-emit compiler check.")
        return created_note + " TypeScript source remains unverified; React builds are not supported without controlled dependencies."
    if preview_url:
        browser = _verify_browser_artifact(project_dir, player)
        if browser["status"] == "cancelled":
            _update("cancelled", verification={"browser_acceptance": browser},
                    summary="Browser acceptance was cancelled; preview is available but unverified.")
            return (created_note + " Browser acceptance was cancelled; the static preview is available but unverified." +
                    preview_note)
        if browser["passed"]:
            _update("browser_smoke_passed", verification={"browser_acceptance": browser},
                    summary="Static browser smoke acceptance passed; full accessibility and external APIs were not tested.")
            shots = ", ".join(browser.get("screenshots", []))
            evidence = f" Browser screenshots: {shots}." if shots else ""
            report = f" Browser report: {browser['report_path']}." if browser.get("report_path") else ""
            return (created_note + " Static preview is running. Headless browser smoke acceptance passed "
                    "for page loading, same-origin links, safe button/form behavior, basic labels, and mobile overflow." +
                    report + evidence + preview_note)
        _update("preview ready", verification={"browser_acceptance": browser},
                summary="Static preview is running; browser acceptance did not pass or was unavailable.")
        return (created_note + " Static preview is running; browser behavior remains unverified: " +
                browser["summary"] + preview_note)
    _update("unverified", summary="Source files were written; no executable acceptance profile applies.")
    return created_note + " No executable acceptance profile applies, so the project remains unverified."


# ─────────────────────────────────────────────────────────────────────────────
#  Improving a folder that already exists
# ─────────────────────────────────────────────────────────────────────────────
# Building from nothing is the easy half. What people actually have is a folder
# that half works, and what they want is "add a settings page to this" or "fix
# whatever is wrong with it" — said out loud, with the folder dropped into the
# upload box. This is that.
#
# WHAT IT WILL NOT DO
#   * Write outside the folder. Every path the model names is resolved and
#     checked against the folder before anything touches the disk.
#   * Delete anything. Removing a user's file on a model's say-so is the one
#     mistake that is not cheap to undo, so the plan cannot ask for it.
#   * Run the project. A folder somebody hands over may be a server, a GUI or a
#     script that sends email. What IS run, in a separate process: changed
#     modules are imported, and in a Thozha project each changed plugin is
#     called the way the app calls it — unless its code can act on the world
#     (send, delete, launch), in which case it is only loaded and validated.
#     See core/code_checks.py.
#
# WHAT IT READS FIRST
#   The project's own rules (AGENTS.md, CLAUDE.md or CONTRIBUTING.md) and, for
#   Thozha itself, the thread-safe `player` methods read out of ui.py. Without
#   them a model writes code that is valid and wrong for this app — widgets
#   built off the Qt thread, a separate window instead of the quiz board.
#
# WHAT MAKES IT SAFE TO SAY YES TO
#   Every file is copied to .jarvis_backup/<time>/ inside the folder before it
#   is changed, and the whole job is one entry on the shared undo stack: "undo"
#   puts every file back and removes the ones it created.

_SKIP_DIRS = {".git", ".hg", ".svn", "node_modules", "venv", ".venv", "env",
              "__pycache__", ".mypy_cache", ".pytest_cache", "dist", "build",
              ".idea", ".vscode", ".next", "target", ".jarvis_backup"}
_BACKUP_DIR     = ".jarvis_backup"
_MAX_FILE_CHARS = 120_000     # bigger than this is generated or data, not code
_CONTEXT_CHARS  = 350_000     # file text sent to plan; MiniMax M3.1 takes 512K tokens
_MAX_TREE       = 1500        # paths listed for the model
_MAX_CHANGES    = 12          # files one request may touch
_FIX_ROUNDS     = 2
_TEST_ROUNDS    = 2           # test → fix → test again

# One folder job at a time. Two at once would write the same files from two
# plans and leave a backup folder that restores neither.
_job_lock = threading.Lock()
_job_name = ""
_JOB_CANCEL_EVENT = threading.Event()

# The current (or last) folder job, as the panel draws it and as the assistant
# reports it when asked "what is it doing?" or "what did it do?". Replaced as a
# whole when a job starts; mutated only by the job's own thread, and copied
# under `_state_lock` by anybody reading it.
_state_lock = threading.Lock()
_JOB: dict = {}
_player_ref = None


_PHASES = {"improve": ["reading", "planning", "writing", "checking", "testing"],
           "build": ["planning", "writing", "checking"]}


def _track_start(folder: Path, model: str, instruction: str, kind: str) -> str:
    """Register this coding job in the shared task store so the island,
    workspace and originating conversation see REAL activity. Returns the task
    id, or '' if the engine is unavailable (the job still runs)."""
    try:
        from core.tasks import desktop
        try:
            from memory.conversations import store as _conv
            cid = _conv().active()
        except Exception:
            cid = ""
        eng = desktop.ensure()
        t = eng.track_external(
            f"{kind} '{folder.name}' with {model}: {instruction}"[:1500], agent="coder",
            title=f"{'Build' if kind == 'build' else 'Improve'} {folder.name}",
            conversation_id=cid, minutes=10)
        return t["id"]
    except Exception as exc:
        print(f"[DevAgent] task tracking unavailable ({type(exc).__name__})")
        return ""


def _track(fn: str, *args, **kw) -> None:
    tid = _JOB.get("task_id") if _JOB else ""
    if not tid:
        return
    try:
        from core.tasks import desktop
        eng = desktop.engine()
        if eng is not None:
            getattr(eng, fn)(tid, *args, **kw)
    except Exception:
        pass


def _new_job(folder: Path, model: str, instruction: str, player,
             kind: str = "improve") -> None:
    global _JOB, _player_ref
    tid = _track_start(folder, model, instruction, kind)
    with _state_lock:
        _JOB = {"folder": folder.name, "path": str(folder), "model": model,
                "kind": kind, "phases": _PHASES[kind],
                "request": instruction, "status": "starting",
                "started": time.time(), "finished": None, "summary": "",
                "files": {}, "steps": [], "result": "", "task_id": tid}
    _player_ref = player
    _publish()


def _job_snapshot() -> dict:
    with _state_lock:
        snap = json.loads(json.dumps(_JOB)) if _JOB else {}
    return snap


def _publish() -> None:
    """Hand the job's current state to the interface, if it can draw one."""
    show = getattr(_player_ref, "show_code_job", None)
    if show is None:
        return
    try:
        show(_job_snapshot())
    except Exception:
        pass


def _update(status: str | None = None, file: str | None = None,
            file_state: str | None = None, **fields) -> None:
    with _state_lock:
        if not _JOB:
            return
        if status:
            _JOB["status"] = status
        if file and file_state:
            _JOB["files"].setdefault(file, {})["state"] = file_state
        _JOB.update(fields)
    _publish()


def _log(player, msg: str) -> None:
    try:
        print(f"[DevAgent] {msg}")
    except UnicodeEncodeError:       # a console on a legacy code page
        pass
    with _state_lock:
        live = bool(_JOB and _JOB.get("finished") is None)
        if live:
            _JOB["steps"].append([round(time.time() - _JOB["started"], 1), msg])
            del _JOB["steps"][:-60]
    if live:
        _track("external_event", str(msg)[:200])
    _publish()
    if player:
        try:
            player.write_log(f"[DevAgent] {msg}")
        except Exception:
            pass


def _status_report() -> str:
    """What the coding agent is doing, or did — for the assistant to say."""
    j = _job_snapshot()
    if not j:
        try:
            from core.codex_workspace import resumable_builds
            pending = resumable_builds(PROJECTS_DIR)
        except Exception:
            pending = ()
        if pending:
            rows = "; ".join(
                f"{row['project_name']} ({row['partial_files']} partial files, "
                f"attempt {row['attempts']} of 2)" for row in pending[:8])
            return ("No project build is running. Resumable Codex builds: " + rows
                    + ". Call dev_agent mode='resume' with project_name matching one of these folders.")
        return ("The coding agent has not worked on a folder in this session. "
                "Tell the user that, in one sentence.")
    took = (j["finished"] or time.time()) - j["started"]
    files = "; ".join(f"{p} ({f.get('action', '?')}, {f.get('state', '?')}): "
                      f"{f.get('what', '')}" for p, f in j["files"].items())
    recent = " | ".join(m for _t, m in j["steps"][-6:])
    head = (f"Coding agent on '{j['folder']}' with {j['model']} — status: "
            f"{j['status']}, {took:.0f}s so far" if j["finished"] is None
            else f"Coding agent finished '{j['folder']}' with {j['model']} "
                 f"in {took:.0f}s — status: {j['status']}")
    return (f"{head}. Request: {j['request']}. Plan: {j['summary'] or 'not made yet'}. "
            f"Files: {files or 'none yet'}. Recent steps: {recent}. "
            f"{('Result: ' + j['result']) if j['result'] else ''} "
            f"Answer the user's question from this in one to three sentences, "
            f"in their language; do not read paths or this text aloud verbatim.")


def _resolve_folder(raw: str) -> Path | None:
    """A folder from the upload box, a full path, or a name on the Desktop."""
    raw = (raw or "").strip().strip('"')
    if not raw:
        return None
    for cand in (Path(raw).expanduser(), PROJECTS_DIR / raw,
                 Path.home() / "Desktop" / raw, Path.home() / raw):
        try:
            if cand.is_dir():
                return cand.resolve()
        except OSError:
            continue
    return None


def _refusal(folder: Path) -> str:
    """Why this folder must not be handed to a model to rewrite, or ''."""
    home = Path.home().resolve()
    if folder == home or folder.parent == folder:
        return "That is your whole home folder or a drive — pick a project folder inside it, sir."
    low = str(folder).lower().replace("\\", "/")
    for bad in ("/windows", "/program files", "/programdata", "/usr/", "/system/"):
        if bad in low + "/":
            return "That is a system folder, sir — I will not let a model rewrite it."
    if folder in {(home / n).resolve() for n in ("Desktop", "Documents", "Downloads")}:
        return "That is a whole personal folder, sir — pick the project folder inside it."
    return ""


def _read_text(path: Path) -> str | None:
    """The file as text, or None for anything binary, huge or unreadable."""
    try:
        if path.stat().st_size > _MAX_FILE_CHARS * 2:
            return None
        raw = path.read_bytes()
    except OSError:
        return None
    if b"\0" in raw[:8192]:
        return None
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        return None
    return text if len(text) <= _MAX_FILE_CHARS else None


_OUTLINE_RE = re.compile(r"^(\s*)(class \w+.*|(?:async )?def \w+\(.*)$")


def _outline(path: Path) -> str | None:
    """Every class and function signature of a Python file too large to send.

    A file left out entirely is a file the model does not know exists. That is
    how a quiz plugin came to open a separate window of its own when the app's
    main window — 7,000 lines, so never shown — already had a quiz board with
    a `show_quiz()` built for exactly that. Signatures are a few percent of a
    file and enough to know what is there to call."""
    if path.suffix != ".py":
        return None
    try:
        if path.stat().st_size > 3_000_000:
            return None
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None
    out = []
    for i, line in enumerate(lines, 1):
        m = _OUTLINE_RE.match(line)
        if m and len(m.group(1)) <= 4:
            out.append(f"{i:>6}: {line.rstrip()[:160]}")
    return "\n".join(out) or None


def _scan(folder: Path) -> tuple[list[str], dict[str, str], dict[str, str]]:
    """(every path, text of every readable file, outline of every Python file
    too large to read in full), skipping dependencies and build output. Paths
    use forward slashes on every system — they go into a prompt and come back
    out of one, and the model writes them that way."""
    import os
    from core.code_checks import Protection
    protection = Protection(folder)
    tree: list[str] = []
    texts: dict[str, str] = {}
    outlines: dict[str, str] = {}
    for root, dirs, files in os.walk(folder):
        dirs[:] = sorted(d for d in dirs if d not in _SKIP_DIRS)
        for name in sorted(files):
            full = Path(root) / name
            rel = full.relative_to(folder).as_posix()
            if protection.reason(rel):
                # Named so the model knows it exists; its contents never go
                # into a prompt — they may be somebody's keys.
                tree.append(f"{rel}   [PROTECTED: never read, never change]")
                continue
            tree.append(rel)
            text = _read_text(full)
            if text is not None:
                texts[rel] = text
            elif (outline := _outline(full)) is not None:
                outlines[rel] = outline
            if len(tree) >= 20_000:
                return tree, texts, outlines
    return tree, texts, outlines


def _context(tree: list[str], texts: dict[str, str], budget: int,
             outlines: dict[str, str] | None = None) -> str:
    """The folder as the model sees it: the full list of paths, then as many
    files as fit — smallest first, so a budget spent on one generated file does
    not crowd out the twenty that hold the actual logic."""
    shown = tree[:_MAX_TREE]
    out = ["FILES IN THE FOLDER:"] + [f"  {p}" for p in shown]
    if len(tree) > len(shown):
        out.append(f"  … and {len(tree) - len(shown)} more")
    used, left_out = 0, []
    for rel in sorted(texts, key=lambda r: len(texts[r])):
        body = texts[rel]
        if used + len(body) > budget:
            left_out.append(rel)
            continue
        out.append(f"\n===== {rel} =====\n{body}")
        used += len(body)
    for rel, outline in (outlines or {}).items():
        if used + len(outline) > budget:
            left_out.append(rel)
            continue
        out.append(f"\n===== {rel} (OUTLINE ONLY — too large to show; these are "
                   f"its classes and functions, with line numbers) =====\n{outline}")
        used += len(outline)
    if left_out:
        out.append("\n(Not shown for length: " + ", ".join(left_out[:40]) + ")")
    return "\n".join(out)


def _json_object(text: str) -> dict:
    """The JSON object in a model's answer, tolerating prose around it —
    with the same decoder plugins get from gemini.parse_json."""
    value = gemini.parse_json(_strip_fences(text))
    if not isinstance(value, dict):
        raise ValueError(f"no JSON object in the reply: {text[:160]!r}")
    return value


def _safe_rel(folder: Path, rel: str) -> str | None:
    """A model-supplied path, as a clean relative path inside the folder, or
    None if it points anywhere else."""
    rel = str(rel or "").strip().replace("\\", "/").lstrip("/")
    if not rel or rel.startswith("~") or ":" in rel:
        return None
    parts = Path(rel).parts
    if ".." in parts or any(p in _SKIP_DIRS for p in parts):
        return None
    try:
        base = folder.resolve()
        (base / rel).resolve().relative_to(base)
    except (ValueError, OSError):
        return None
    return Path(rel).as_posix()


def _plan_changes(folder: Path, instruction: str, context: str) -> dict:
    prompt = f"""You are a senior engineer changing an existing project.

Project folder: {folder.name}
Request: {instruction}

{context}

Decide which files to change or create to fulfil the request. Return ONLY JSON:
{{
  "summary": "one or two sentences, spoken to the user, saying what you will do",
  "changes": [
    {{"path": "relative/path.ext", "action": "edit", "what": "exactly what to change in this file"}},
    {{"path": "new/file.ext", "action": "create", "what": "what this new file contains"}}
  ]
}}

Rules:
- "action" is "edit" for a file listed above, "create" for a new one. Never delete or rename files.
- Files marked PROTECTED (secrets, local settings, personal data) must never be
  changed, and nothing needs them to be: settings are changed by the program at
  run time through its own settings code, not by editing its config files.
- Paths are relative to the project folder, with forward slashes.
- Change only what the request needs — at most {_MAX_CHANGES} files.
- Keep the project's existing style, structure and libraries. Before writing
  anything new, look for something the project already has for the job — an
  existing function, panel or helper — and use it.
- Each file is written separately, so the files can only fit together if the
  plan says how. Order "changes" so that a file comes BEFORE every file that
  imports it, calls it or launches it. In "what", name the exact functions,
  arguments, command-line flags and data keys a file provides or uses, and use
  the same names in every file that refers to them.
- If the request is unclear or impossible, return an empty "changes" list and explain in "summary".

JSON:"""
    resp = _get_model(MODEL_PLANNER).generate_content(prompt)
    return _json_object(resp.text)


_PLACEHOLDER = re.compile(
    r"(rest of (the )?(file|code)|remaining code|unchanged code|code unchanged|"
    r"same as before|existing code here|\.\.\. ?\(?unchanged)", re.IGNORECASE)


def _rejected(rel: str, old: str, new: str) -> str:
    """Why a new version of a file must not be saved, or ''."""
    if _looks_truncated(old, new):
        return "the model returned an incomplete file"
    from core.code_checks import dropped_data
    lost = dropped_data(rel, old, new) if old else ""
    if lost:
        return f"the new version silently drops existing settings ({lost})"
    return ""


def _looks_truncated(old: str, new: str) -> bool:
    """A model that answers with "# rest of the file unchanged" has not written
    the file — saving it would delete everything that comment stands for."""
    if not new.strip():
        return True
    if _PLACEHOLDER.search(new) and not _PLACEHOLDER.search(old or ""):
        return True
    return bool(old) and len(old) > 2000 and len(new) < len(old) * 0.3


_WRITTEN_CHARS = 150_000    # code from earlier files of the same job, per prompt


def _written_block(written: dict[str, str], rel: str) -> str:
    """The files this job has already written, in full — the ones `rel` must
    agree with. The reason this exists: a plugin and the window it launched
    were written in separate calls, each seeing only a one-line description of
    the other, and the plugin passed command-line flags the window did not
    accept. It failed silently on every use."""
    parts, used = [], 0
    for path, text in written.items():
        if path == rel or used + len(text) > _WRITTEN_CHARS:
            continue
        parts.append(f"===== {path} (ALREADY WRITTEN in this change — final) =====\n{text}")
        used += len(text)
    if not parts:
        return ""
    return ("\nFiles already written as part of this same change. They are final:\n"
            "use exactly the names, signatures, command-line flags and data keys\n"
            "they define — do not guess or invent your own.\n\n"
            + "\n".join(parts) + "\n")


def _write_change(change: dict, plan: dict, instruction: str, context: str,
                  current: str, error: str = "",
                  written: dict[str, str] | None = None) -> str:
    rel, action = change["path"], change.get("action", "edit")
    other = "\n".join(f"  - [{c.get('action')}] {c['path']}: {c.get('what', '')}"
                      for c in plan["changes"] if c["path"] != rel)
    fix = (f"\nThe previous version of this file has a problem that must be "
           f"fixed:\n{error}\n") if error else ""
    shown = (f"Current content of {rel}:\n{current}" if current
             else "This file does not exist yet.")
    prompt = f"""You are a senior engineer changing an existing project.

Overall request: {instruction}
This file: {rel} ({'create a new file' if action == 'create' else 'edit the existing file'})
What to do in this file: {change.get('what', '')}
Other files being changed at the same time:
{other or '  (none)'}
{fix}{_written_block(written or {}, rel)}
The rest of the project, for reference:
{context}

{shown}

Rules for the code:
- Anything this file imports, calls or launches from another project file must
  match that file exactly — names, arguments, command-line flags, data keys.
- Never throw away errors from code you start or call: no output sent to
  DEVNULL without a log, no success reported without checking it happened.

Return ONLY the complete new content of {rel} — every line, not just the
changed parts. No explanation, no markdown fences, no placeholders such as
"rest of file unchanged".

Content of {rel}:"""
    resp = _get_model(MODEL_WRITER).generate_content(prompt)
    return _strip_fences(resp.text) + "\n"


def _review_interfaces(instruction: str, written: dict[str, str],
                       texts: dict[str, str], rules: str = "") -> dict[str, str]:
    """{path: problem} for files of this change that do not fit together.

    A syntax check passes two files that are each perfectly valid and cannot
    work with one another. This asks the model to read every file of the
    change side by side — plus the existing files they refer to — and name
    the mismatches: a flag one passes that the other does not accept, a
    function imported under a name that does not exist, a key written as one
    word and read as another."""
    if len(written) < 1:
        return {}
    shown, used = [], 0
    for path, text in written.items():
        shown.append(f"===== {path} (NEW/CHANGED) =====\n{text}")
        used += len(text)
    # Existing files the changed ones mention by module or file name.
    for path, text in texts.items():
        if path in written or used > _WRITTEN_CHARS * 2:
            continue
        stem = Path(path).stem
        if any(stem and (stem in t) for t in written.values()):
            shown.append(f"===== {path} (EXISTING, unchanged) =====\n{text}")
            used += len(text)
    # The project's rules and API list go in too. Without them the reviewer
    # saw a plugin calling player.show_quiz, could not find show_quiz in the
    # files it was shown (ui.py is too large to include), and reported a
    # problem that did not exist — a rewrite of a correct file for nothing.
    known = (f"PROJECT RULES AND THE PROJECT'S EXISTING API — everything listed "
             f"here exists; do not report it as missing:\n{rules}\n\n") if rules else ""
    prompt = f"""You are reviewing a code change before it ships.
Request it implements: {instruction}

{known}{chr(10).join(shown)}

Check ONLY whether these files work TOGETHER: every import resolves to a name
that exists, every call matches the callee's parameters, every command-line
flag passed to another file is one that file's argument parser accepts, every
data key written is the key that is read, every file path points at a file
that exists. Ignore style. Report only what you can point to in the code
above — never a function you merely could not see.

Return ONLY JSON: {{"problems": [{{"path": "file that must change", "problem": "what is wrong and exactly how to fix it"}}]}}
Return {{"problems": []}} when everything fits.

JSON:"""
    resp = _get_model(MODEL_PLANNER).generate_content(prompt)
    out: dict[str, str] = {}
    for item in (_json_object(resp.text).get("problems") or []):
        if isinstance(item, dict) and item.get("path") in written and item.get("problem"):
            out[item["path"]] = (out.get(item["path"], "") + " " + str(item["problem"])).strip()
    return out


def _syntax_error(rel: str, text: str) -> str:
    """'' when the file parses, else the error. Only formats that can be
    checked without running anything."""
    try:
        if rel.endswith(".py"):
            compile(text, rel, "exec")
        elif rel.endswith(".json"):
            json.loads(text)
    except SyntaxError as e:
        return f"{type(e).__name__}: {e.msg} (line {e.lineno})"
    except ValueError as e:
        return f"invalid JSON: {e}"
    return ""


_BRIEF_DIR = BASE_DIR / "config" / "project_briefs"


def _project_brief(folder: Path, context: str, stack: dict, player=None) -> str:
    """How this project works, written by the model once and cached.

    A project without an AGENTS.md still has rules — how its parts connect,
    where new features go, what runs where — they are just not written down.
    Every file the model writes is better for knowing them, so they are worked
    out first, from the whole project at once, and kept until the project's
    files change. Kept in this app's config folder, not in the user's project."""
    from core.code_checks import fingerprint
    key = hashlib.sha1(str(folder).lower().encode()).hexdigest()[:16]
    cache = _BRIEF_DIR / f"{key}.json"
    fp = fingerprint(folder)
    try:
        saved = json.loads(cache.read_text(encoding="utf-8"))
        if saved.get("fingerprint") == fp and saved.get("brief"):
            _log(player, "Using what I learned about this project last time.")
            return saved["brief"]
    except (OSError, ValueError):
        pass
    _log(player, "Studying how this project works…")
    prompt = f"""You are a senior engineer joining this project. Study it and write the
rules another engineer must follow to change it WITHOUT breaking it.

{context}

Write at most 60 lines of Markdown, specific to THIS project — no generic advice:
- Architecture: the main parts, what each does, how they connect and in what
  order things run (startup, threads/processes/event loops, request flow).
- Extension points: how a new feature of the usual kind is added here (a new
  route, component, command, plugin, model, screen…) — which files, which
  registration step, which existing helpers to reuse.
- Runtime constraints that are easy to break: threading, async, global state,
  UI-thread rules, configuration and secrets, file locations.
- Conventions: naming, error handling, logging, testing style.
- Things that already exist and must be reused rather than rebuilt.

Markdown:"""
    try:
        brief = _strip_fences(_get_model(MODEL_PLANNER).generate_content(prompt).text)
    except Exception as e:
        _log(player, f"Could not study the project: {str(e)[:150]}")
        return ""
    brief = "## How this project works (studied from its code)\n\n" + brief.strip()
    try:
        _BRIEF_DIR.mkdir(parents=True, exist_ok=True)
        cache.write_text(json.dumps({"folder": str(folder), "fingerprint": fp,
                                     "brief": brief}), encoding="utf-8")
    except OSError:
        pass
    return brief


def _refresh_brief(folder: Path) -> None:
    """Mark a cached study as current for the project as it now stands."""
    try:
        from core.code_checks import fingerprint
        key = hashlib.sha1(str(folder).lower().encode()).hexdigest()[:16]
        cache = _BRIEF_DIR / f"{key}.json"
        saved = json.loads(cache.read_text(encoding="utf-8"))
        saved["fingerprint"] = fingerprint(folder)
        cache.write_text(json.dumps(saved), encoding="utf-8")
    except (OSError, ValueError, ImportError):
        pass


def _blame(output: str, written: dict[str, str]) -> list[str]:
    """Which changed files a failing test run points at — the ones its output
    names, or, when it names none, every changed source file."""
    named = [r for r in written if r in output or Path(r).name in output]
    if named:
        return named
    code = [r for r in written if Path(r).suffix not in (".md", ".txt", ".rst")]
    return code[:4]


def _test_and_fix(folder: Path, written: dict[str, str], changes: list,
                  plan: dict, instruction: str, context: str, player,
                  stack: dict | None = None, originals: dict | None = None,
                  baseline: dict | None = None) -> dict:
    """Check the written files — syntax for every format, safe imports, the
    project's own tests against how they stood before, and any profile's
    rules — rewrite whatever fails, repeat. Returns what still fails."""
    try:
        from core.code_checks import (detect_stack, run_tests, runtime_problems,
                                      static_problems, test_regressions)
    except Exception as e:
        _log(player, f"Testing unavailable: {str(e)[:120]}")
        return {}
    stack = stack or detect_stack(folder)
    originals = originals or {}
    _update("testing")
    problems: dict[str, str] = {}
    for round_no in range(_TEST_ROUNDS + 1):
        _log(player, "Testing the changed files…")
        problems = static_problems(folder, written, stack)
        # A file already failing a rule is rewritten anyway; running it first
        # would only spend up to half a minute watching it freeze.
        to_run = {r: t for r, t in written.items() if r not in problems}
        for rel, p in runtime_problems(folder, to_run, originals, stack,
                                       log=lambda m: _log(player, m)).items():
            problems[rel] = (problems.get(rel, "") + " " + p).strip()
        if stack.get("test_cmd") and not problems:
            _log(player, f"Running the project's own tests ({stack['test_name']})…")
            broke = test_regressions(baseline, run_tests(folder, stack))
            if broke:
                for rel in _blame(broke, written):
                    problems[rel] = (problems.get(rel, "") + " " + broke).strip()
            else:
                _log(player, "The project's tests pass as they did before.")
        problems = {r: p for r, p in problems.items() if r in written}
        if not problems:
            _log(player, "All changed files passed their tests.")
            return {}
        for rel, p in problems.items():
            _update(file=rel, file_state="broken")
            _log(player, f"Test failed — {rel}: {p[:220]}")
        if round_no == _TEST_ROUNDS:
            break
        for rel, p in problems.items():
            c = next((x for x in changes if x["path"] == rel), None)
            if c is None:
                continue
            _update(file=rel, file_state="fixing")
            _log(player, f"Fixing {rel}…")
            try:
                new = _write_change(c, plan, instruction, context, written[rel],
                                    error=p, written=written)
            except Exception as e:
                _log(player, f"Fix failed for {rel}: {str(e)[:150]}")
                continue
            why = _rejected(rel, written[rel], new) or (
                "it does not parse" if _syntax_error(rel, new) else "")
            if why:
                _log(player, f"Kept the previous {rel}: {why}.")
                continue
            (folder / rel).write_text(new, encoding="utf-8", newline="")
            written[rel] = new
            _update(file=rel, file_state="done")
    return problems


def _improve_folder(folder: Path, instruction: str, player=None) -> str:
    """Plan, back up, write, check, fix, register undo. Runs to completion and
    returns the summary; the caller decides whether that is on a thread."""
    started = time.monotonic()
    provider = _coding_provider()
    who = provider.partition("@")[2] or provider or "the background-request models"
    _log(player, f"Improving '{folder.name}' with {who}…")

    _update("reading")
    tree, texts, outlines = _scan(folder)
    if not texts:
        return f"I found no readable source files in '{folder.name}', sir."
    _log(player, f"Read {len(texts)} of {len(tree)} files"
                 + (f", outlined {len(outlines)} large ones." if outlines else "."))
    context = _context(tree, texts, _CONTEXT_CHARS, outlines)
    # Understand the project before touching it: what it is, its own rules,
    # and — when it has no rules file — a brief written once and cached.
    stack, baseline = None, None
    try:
        from core.code_checks import (describe_stack, detect_stack, project_guide,
                                      rules_file, run_tests)
        stack = detect_stack(folder)
        _log(player, f"Project: {describe_stack(stack)}")
        guide = project_guide(folder, stack)
        rf = rules_file(folder)
        if rf is not None:
            _log(player, f"Read the project's rules ({rf.name}).")
        else:
            brief = _project_brief(folder, context, stack, player)
            if brief:
                guide = brief + "\n\n" + guide
        if stack.get("test_cmd"):
            # How the tests stand BEFORE the change, so afterwards only
            # failures the change caused are blamed on it.
            _log(player, f"Running the project's tests first ({stack['test_name']})…")
            baseline = run_tests(folder, stack)
            if baseline and not baseline["ok"]:
                _log(player, f"{len(baseline['failed']) or 'Some'} test(s) already "
                             f"fail before any change; those will not be blamed on it.")
    except Exception as e:
        guide = ""
        _log(player, f"Could not study the project: {str(e)[:150]}")
    if guide:
        # In front of everything else, because it decides HOW the code must
        # be written — the files only show what is already there.
        context = ("PROJECT RULES — every change must follow these exactly:\n"
                   f"{guide}\n\n{context}")

    _update("planning")
    _log(player, "Planning the changes…")
    try:
        plan = _plan_changes(folder, instruction, context)
    except Exception as e:
        return f"Planning failed, sir: {str(e)[:200]}"

    from core.code_checks import Protection
    protection = Protection(folder)
    changes = []
    for c in plan.get("changes") or []:
        if not isinstance(c, dict):
            continue
        rel = _safe_rel(folder, c.get("path", ""))
        if rel is None:
            _log(player, f"Skipped a path outside the folder: {c.get('path')!r}")
            continue
        why = protection.reason(rel)
        if why:
            _log(player, f"Refused to touch {rel}: {why}.")
            continue
        if any(x["path"] == rel for x in changes):
            continue
        action = "edit" if (folder / rel).exists() else "create"
        if action == "edit" and rel not in texts:
            _log(player, f"Skipped {rel}: not a text file I can edit safely.")
            continue
        changes.append({**c, "path": rel, "action": action})
    changes = changes[:_MAX_CHANGES]
    plan["changes"] = changes
    summary = str(plan.get("summary") or "").strip()
    if not changes:
        return summary or "I could not work out a change to make, sir."
    with _state_lock:
        if _JOB:                  # absent when called outside a background job
            _JOB["files"] = {c["path"]: {"action": c["action"],
                                         "what": str(c.get("what", "")),
                                         "state": "waiting"} for c in changes}
            _JOB["summary"] = summary
    _update("writing")
    _log(player, f"Plan: {summary}")
    for c in changes:
        _log(player, f"  {c['action']:6} {c['path']}")

    stamp = time.strftime("%Y%m%d-%H%M%S")
    backup = folder / _BACKUP_DIR / stamp
    edited: list[str] = []
    created: list[str] = []
    written: dict[str, str] = {}

    for c in changes:
        rel = c["path"]
        target = folder / rel
        current = texts.get(rel, "")
        _update(file=rel, file_state="writing")
        _log(player, f"Writing {rel}…")
        try:
            new = _write_change(c, plan, instruction, context, current,
                                written=written)
        except Exception as e:
            _update(file=rel, file_state="failed")
            _log(player, f"Could not write {rel}: {str(e)[:150]}")
            continue
        why = _rejected(rel, current, new)
        if why:
            _update(file=rel, file_state="skipped")
            _log(player, f"Kept {rel} as it was — {why}.")
            continue
        if c["action"] == "edit":
            dest = backup / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(target, dest)
            edited.append(rel)
        else:
            created.append(rel)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(new, encoding="utf-8", newline="")
        written[rel] = new
        _update(file=rel, file_state="done")

    if not written:
        return ("I planned the change but could not write any of it, sir. "
                "Nothing in the folder was touched.")

    # Check that the files fit each other, then that each one parses.
    _update("checking")
    _log(player, "Checking that the changed files fit together…")
    try:
        mismatched = _review_interfaces(instruction, written, texts, rules=guide)
    except Exception as e:
        mismatched = {}
        _log(player, f"Cross-file review skipped: {str(e)[:150]}")
    for rel, problem in mismatched.items():
        _update(file=rel, file_state="fixing")
        _log(player, f"Fixing {rel}: {problem[:160]}")
        c = next(x for x in changes if x["path"] == rel)
        try:
            new = _write_change(c, plan, instruction, context, written[rel],
                                error=problem, written=written)
        except Exception as e:
            _log(player, f"Fix failed for {rel}: {str(e)[:150]}")
            continue
        why = _rejected(rel, written[rel], new)
        if why:
            _log(player, f"Kept the previous {rel} — {why}.")
        else:
            (folder / rel).write_text(new, encoding="utf-8", newline="")
            written[rel] = new
        _update(file=rel, file_state="done")
    if not mismatched:
        _log(player, "The changed files fit together.")

    for round_no in range(_FIX_ROUNDS + 1):
        broken = {rel: err for rel, text in written.items()
                  if (err := _syntax_error(rel, text))}
        if not broken or round_no == _FIX_ROUNDS:
            break
        for rel, err in broken.items():
            _update(file=rel, file_state="fixing")
            _log(player, f"Fixing {rel}: {err}")
            c = next(x for x in changes if x["path"] == rel)
            try:
                new = _write_change(c, plan, instruction, context,
                                    written[rel], error=err, written=written)
            except Exception as e:
                _log(player, f"Fix failed for {rel}: {str(e)[:150]}")
                continue
            why = _rejected(rel, written[rel], new)
            if why:
                _log(player, f"Kept the previous {rel} — {why}.")
            else:
                (folder / rel).write_text(new, encoding="utf-8", newline="")
                written[rel] = new
            _update(file=rel, file_state="done")
    still_broken = [rel for rel, text in written.items() if _syntax_error(rel, text)]
    for rel in still_broken:
        _update(file=rel, file_state="broken")

    # Test the result the way the app will use it, and fix what fails.
    failing = _test_and_fix(folder, written, changes, plan, instruction,
                            context, player, stack=stack, originals=texts,
                            baseline=baseline)

    def restore() -> str:
        for rel in edited:
            try:
                shutil.copy2(backup / rel, folder / rel)
            except OSError:
                pass
        for rel in created:
            try:
                (folder / rel).unlink()
            except OSError:
                pass
        return f"Put '{folder.name}' back as it was before the change."

    try:
        from core.undo import push_undo
        push_undo(f"changes to {folder.name}", restore)
    except Exception:
        pass

    # What was learned about the project still holds after a change made
    # within its rules — without this, every job would invalidate the study
    # and pay for it again on the next request.
    _refresh_brief(folder)

    _open_vscode(folder)
    took = time.monotonic() - started
    parts = []
    if edited:
        parts.append(f"changed {len(edited)} file{'s' if len(edited) != 1 else ''} "
                     f"({', '.join(edited)})")
    if created:
        parts.append(f"created {len(created)} ({', '.join(created)})")
    msg = f"Done with '{folder.name}' in {took:.0f}s: {' and '.join(parts)}."
    if summary:
        msg += f" {summary}"
    if still_broken:
        msg += f" These still have syntax errors: {', '.join(still_broken)}."
    if failing:
        msg += (" These still fail their test and need a look: "
                + "; ".join(f"{r} — {p[:160]}" for r, p in failing.items()) + ".")
    elif written:
        msg += " Every changed file loaded and passed its test."
    if edited:
        msg += f" Originals are in {_BACKUP_DIR}/{stamp}; say 'undo' to restore them."
    else:
        msg += " Say 'undo' to remove the new files."
    _log(player, msg)
    return msg


def _start_improve(folder_raw: str, instruction: str, speak=None, player=None) -> str:
    """Start a folder job in the background and answer at once.

    A job reads the whole project and writes several files, each a minute or
    more from a reasoning model. Holding the voice connection's tool call open
    for that long leaves the assistant mute for the duration — so the job runs
    on its own thread, the assistant says it has started, and the result is
    handed back into the conversation when it is ready."""
    global _job_name
    folder = _resolve_folder(folder_raw)
    if folder is None:
        return ("I need a project folder for that, sir — drop one into the upload "
                "box, or tell me its path.")
    why = _refusal(folder)
    if why:
        return why
    if not _job_lock.acquire(blocking=False):
        return f"I am still working on '{_job_name}', sir. One folder at a time."
    _job_name = folder.name

    who = _coding_provider().partition("@")[2] or "the coding model"
    _new_job(folder, who, instruction, player, kind="improve")
    return _run_job(lambda: _improve_folder(folder, instruction, player),
                    folder.name, who, speak, player)


def _run_job(job, name: str, who: str, speak=None, player=None) -> str:
    """Run a coding job on its own thread and answer the tool call at once.

    Both kinds of job take minutes. Run inside the tool call, they held the
    voice connection's receive loop for the whole time: the assistant could not
    answer anything said meanwhile, and a connection left waiting that long is
    one the server may drop. So the call returns straight away, the panel shows
    the work, and the result comes back into the conversation when it is done.
    The caller must already hold `_job_lock`; it is released here."""
    _JOB_CANCEL_EVENT.clear()

    def work():
        status = "done"
        try:
            result = job()
            with _state_lock:
                states = [f.get("state") for f in _JOB["files"].values()]
                wrote = any(state == "done" for state in states)
                file_failed = any(state == "failed" for state in states)
                acceptance_status = str(_JOB.get("status") or "")
            if acceptance_status == "cancelled":
                status = "cancelled"
            elif acceptance_status in ("resumable", "partial"):
                status = acceptance_status
            elif not wrote:
                status = "nothing changed"
            elif (file_failed or "couldn't fully fix" in result or "could not" in result.lower()
                  or "static syntax checks found issues" in result
                  or "still fail their test" in result):
                status = "finished with problems"
            elif acceptance_status in ("verified", "tested", "browser_smoke_passed", "built",
                                       "compiled", "preview ready", "unverified"):
                status = acceptance_status
        except Exception as e:
            try:
                from core.codex_workspace import CodexWorkspaceError
                is_codex_error = isinstance(e, CodexWorkspaceError)
            except Exception:
                is_codex_error = False
            if is_codex_error:
                status = "cancelled" if _JOB_CANCEL_EVENT.is_set() else "failed"
                result = f"The Codex project job on '{name}' {status}: {str(e)[:200]}"
            else:
                status = "failed"
                result = f"The coding job on '{name}' failed: {type(e).__name__}: {str(e)[:200]}"
            _log(player, result)
        finally:
            _job_lock.release()
        _update(status, result=result, finished=time.time())
        # Terminal state for the shared task store. Only an explicit acceptance
        # status counts as done; "unverified"/"partial" deliverables are
        # recorded as done-with-result whose text carries that limitation.
        _track("external_finish",
               "cancelled" if status == "cancelled"
               else "failed" if status in ("failed", "nothing changed")
               else "done",
               result=f"[{status}] {result}"[:4000],
               error=(result[:300] if status in ("failed", "nothing changed") else ""))
        if speak:
            speak(f"[DEV_AGENT_DONE] {result[:900]} | Tell the user briefly, in one "
                  f"or two sentences, what was done. Do not read file paths aloud.")

    threading.Thread(target=work, daemon=True, name="dev_agent-job").start()
    # Kept short on purpose: this is what the assistant turns into speech, and
    # every word here is time before the user hears anything.
    return (f"[STARTED] The coding agent ({who}) is now working on "
            f"'{name}' in the background; progress is on screen. Say ONE "
            f"short sentence that it has started and you will tell them when it "
            f"finishes. Nothing else.")


def _start_build(description: str, language: str, project_name: str,
                 timeout: int, speak=None, player=None) -> str:
    """A new project, built in the background like a folder job."""
    global _job_name
    if not _job_lock.acquire(blocking=False):
        return f"I am still working on '{_job_name}', sir. One job at a time."
    codex_build = _coding_provider().split("@", 1)[0] == "codex_cli"
    name = (_codex_project_name(project_name, description) if codex_build else
            (re.sub(r"[^\w\-]", "_", project_name) if project_name else "new project"))
    _job_name = name
    selected = _coding_provider()
    who = ("Codex CLI" if selected.split("@", 1)[0] == "codex_cli"
           else selected.partition("@")[2] or "the coding model")
    _new_job(PROJECTS_DIR / name, who, description, player, kind="build")
    if codex_build:
        job = lambda: _build_project_with_codex(description, project_name,
                                                timeout, player=player)
    else:
        job = lambda: _build_project(description, language, project_name,
                                     timeout, speak=None, player=player)
    return _run_job(job, name, who, speak, player)


def _start_resume(project_name: str, speak=None, player=None) -> str:
    """Resume one saved Codex workspace attempt after an interruption."""
    global _job_name
    raw = str(project_name or "").strip()
    if not raw:
        pending = _status_report()
        return pending if "Resumable Codex builds:" in pending else (
            "Name the project folder whose Codex build you want to resume.")
    name = _codex_project_name(raw, raw)
    try:
        from core.codex_workspace import resumable_builds
        pending = resumable_builds(PROJECTS_DIR)
    except Exception as exc:
        return f"Resume status is unavailable ({type(exc).__name__})."
    if not any(row.get("project_name") == name for row in pending):
        return f"No bounded Codex resume attempt is available for '{name}'."
    if not _job_lock.acquire(blocking=False):
        return f"I am still working on '{_job_name}', sir. One job at a time."
    _job_name = name
    folder = PROJECTS_DIR / name
    _new_job(folder, "Codex CLI", f"Resume interrupted build '{name}'", player, kind="build")
    job = lambda: _build_project_with_codex("", name, 600, player=player, resume=True)
    return _run_job(job, name, "Codex CLI", speak, player)


def dev_agent(
    parameters: dict,
    response=None,
    player=None,
    session_memory=None,
    speak=None,
) -> str:
    p            = parameters or {}
    description  = p.get("description", "").strip()
    mode         = str(p.get("mode") or "").strip().lower()
    folder       = str(p.get("folder") or "").strip()
    if mode == "profiles":
        from core.project_profiles import describe_profiles
        return describe_profiles()
    if mode == "resume":
        return _start_resume(str(p.get("project_name") or folder or ""),
                             speak=speak, player=player)
    if mode == "status":
        result = _status_report()
        try:
            from core.preview_server import active_previews
            previews = active_previews()
        except Exception:
            previews = ()
        if previews:
            result += " Active static previews: " + ", ".join(info.url for info in previews[:5])
        return result
    if mode == "cancel":
        if not _job_lock.locked():
            return "There is no active coding job to cancel, sir."
        current = _job_snapshot()
        if current.get("kind") != "build" or current.get("model") != "Codex CLI":
            return "Cancellation is available for active Codex CLI project builds only, sir."
        _JOB_CANCEL_EVENT.set()
        _update("cancelling")
        return "Cancellation requested. I will stop the active Codex workspace job."
    if mode in ("preview", "stop_preview"):
        target = _resolve_folder(folder)
        if target is None:
            return "Name an existing project folder to preview or stop, sir."
        try:
            root = PROJECTS_DIR.resolve()
            if target.parent.resolve() != root:
                return "For safety, static previews are limited to project folders inside JarvisProjects."
            if mode == "stop_preview":
                from core.preview_server import stop_static_preview
                stopped = stop_static_preview(target)
                return ("Static preview stopped." if stopped
                        else "There is no active preview for that project.")
            from core.preview_server import start_static_preview
            info = start_static_preview(_preferred_preview_dir(target), approved_root=PROJECTS_DIR)
            return f"Static preview is running at {info.url}."
        except Exception as e:
            return f"Static preview unavailable: {type(e).__name__}."
    if mode == "improve" or (folder and mode != "build"):
        if not description:
            return "Tell me what to change in the folder, sir."
        return _start_improve(folder, description, speak=speak, player=player)
    language     = p.get("language", "python").strip()
    project_name = p.get("project_name", "").strip()
    # The execution budget is host policy. Do not let a model-selected timeout
    # silently truncate a complex project (the prior 120s default did exactly
    # that); keep one bounded six-minute Codex attempt and one explicit resume.
    timeout = 600 if _coding_provider().split("@", 1)[0] == "codex_cli" else 30

    if not description:
        return "Please describe the project you want me to build, sir."

    return _start_build(description, language, project_name, timeout,
                        speak=speak, player=player)


# ── Tool declaration (auto-discovered by core/action_loader.py) ──────────────
TOOL = {
    "name": "dev_agent",
    "tier": "core",
    "brief": ("Build a new project in JarvisProjects, improve an uploaded or named workspace, "
              "or inspect/cancel a coding job. Generated source is statically checked and "
              "never executed by this profile."),
    "description": (
        "The coding agent, running on the user's chosen coding model. "
        "mode='profiles' lists actual build and verification coverage. "
        "mode='improve' changes an EXISTING project folder — the uploaded one or "
        "a path they name: fixes bugs, adds features, refactors. When a folder is "
        "uploaded, ANY request to add, create or change something is improve. "
        "Both modes run in the background with progress on screen. "
        "mode='build' creates a brand-new standalone project, only when no "
        "folder is meant. mode='preview' starts a loopback-only static preview "
        "for a generated folder, and mode='stop_preview' stops it. "
        "mode='status' reports jobs/previews and resumable projects; mode='resume' "
        "continues one interrupted Codex workspace attempt by project_name; mode='cancel' "
        "stops a Codex build. Codex gets a 600s overall deadline, 240s without a structured "
        "progress event, and at most one explicit resume. Individual connection and model-call "
        "deadlines are internal to Codex CLI and are not separately observable here. "
        "Before calling with improve or build, FIRST say one short sentence that "
        "you are handing it to the coding agent, then call it in the same turn."),
    "parameters": {
        "type": "OBJECT",
        "properties": {
            "description": {
                "type": "STRING",
                "description": "build: what the project should do. improve: what to change in the folder, in the user's words"
            },
            "mode": {
                "type": "STRING",
                "description": "'profiles' lists coverage; 'improve' changes a folder; 'build' creates a project; 'resume' continues one interrupted Codex build by project_name; 'preview' or 'stop_preview' manages preview; 'status' reports active and resumable work; 'cancel' stops an active build"
            },
            "folder": {
                "type": "STRING",
                "description": "improve, preview, or stop_preview: the folder path. Improve may use the upload box when this is empty."
            },
            "language": {
                "type": "STRING",
                "description": "Programming language (default: python)"
            },
            "project_name": {
                "type": "STRING",
                "description": "Optional project folder name"
            },
        },
        "required": []
    },
    "handler": dev_agent,
}
