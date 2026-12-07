"""Bounded browser smoke acceptance for generated static web artifacts.

Only a fresh, headless Playwright context is used. The candidate is served as
read-only static content on loopback; browser requests outside that exact
origin are aborted. This is a useful runtime smoke check, not a substitute for
OS-level network isolation or a user-led visual review.
"""
from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time
from dataclasses import asdict, dataclass, field
from http.server import HTTPServer, SimpleHTTPRequestHandler
from pathlib import Path
from urllib.parse import urljoin, urlparse


MAX_RUNTIME_SECONDS = 45
MAX_LINKS = 24
MAX_BUTTONS = 16
MAX_FORMS = 8
MAX_REQUEST_BYTES = 8 * 1024 * 1024
_SECRET_NAMES = {".env", ".npmrc", ".netrc", "api_keys.json", "credentials.json", "token.json"}
_SENSITIVE_ACTION = re.compile(r"\b(delete|remove|purchase|pay|order|checkout|send|submit|save|logout|sign out|erase)\b", re.I)


@dataclass
class BrowserAcceptance:
    status: str
    passed: bool
    summary: str
    preview_url: str = ""
    report_path: str = ""
    screenshots: tuple[str, ...] = ()
    checks: dict = field(default_factory=dict)


def _safe_root(root: Path) -> Path:
    root = Path(root).expanduser()
    if root.is_symlink() or not root.is_dir():
        raise ValueError("browser acceptance needs a real project directory")
    resolved = root.resolve(strict=True)
    # Serve only the exportable site subtree; hidden configuration is never
    # exposed even when present in a generated project.
    if not (resolved / "index.html").is_file():
        raise ValueError("browser acceptance needs an index.html at the site root")
    return resolved


def _handler_for(root: Path):
    class ReadOnlySiteHandler(SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(root), **kwargs)

        def log_message(self, _format, *_args):
            return

        def list_directory(self, _path):
            self.send_error(403)
            return None

        def translate_path(self, request_path):
            path = super().translate_path(request_path)
            candidate = Path(path)
            try:
                resolved = candidate.resolve(strict=False)
                rel = resolved.relative_to(root)
            except (OSError, ValueError):
                return str(root / "__blocked_path__")
            if any(part.startswith(".") or part.lower() in _SECRET_NAMES for part in rel.parts):
                return str(root / "__blocked_hidden_file__")
            if candidate.is_symlink() or resolved.is_symlink():
                return str(root / "__blocked_symlink__")
            if resolved.is_dir():
                resolved = resolved / "index.html"
            return str(resolved)

        def send_head(self):
            path = Path(self.translate_path(self.path))
            try:
                if not path.is_file() or path.stat().st_size > MAX_REQUEST_BYTES:
                    self.send_error(404)
                    return None
            except OSError:
                self.send_error(404)
                return None
            return super().send_head()

    return ReadOnlySiteHandler


def _same_origin(url: str, origin: str) -> bool:
    try:
        a, b = urlparse(url), urlparse(origin)
        return a.scheme in ("http", "https") and (a.scheme, a.hostname, a.port) == (
            b.scheme, b.hostname, b.port)
    except ValueError:
        return False


def _worker(site_root: Path, artifact_root: Path, timeout_seconds: int,
            cancel_event: threading.Event | None = None) -> BrowserAcceptance:
    try:
        from playwright.sync_api import TimeoutError as PlaywrightTimeout  # type: ignore
        from playwright.sync_api import sync_playwright  # type: ignore
    except ImportError:
        return BrowserAcceptance("unavailable", False,
                                 "Playwright is not installed; browser behavior remains unverified.")

    site_root = _safe_root(site_root)
    artifact_root.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        artifact_root.chmod(0o700)
    except OSError:
        pass
    server = HTTPServer(("127.0.0.1", 0), _handler_for(site_root))
    server.timeout = 0.25
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.1},
                              name="thozha-browser-preview", daemon=True)
    thread.start()
    origin = f"http://127.0.0.1:{server.server_address[1]}"
    results: dict = {
        "page_load": False, "runtime_errors": [], "blocked_external_requests": 0,
        "unsafe_navigations": [],
        "http_errors": [],
        "internal_links": [], "buttons": [], "forms": [], "responsive": {},
        "accessibility": {},
    }
    screenshots = []
    page_errors: list[str] = []
    deadline = time.monotonic() + timeout_seconds
    browser = None

    def check_cancelled():
        if cancel_event is not None and cancel_event.is_set():
            raise InterruptedError("browser acceptance cancelled")
        if time.monotonic() >= deadline:
            raise TimeoutError("browser acceptance time budget exhausted")

    def recover_unsafe_navigation(page):
        if not _same_origin(page.url, origin):
            results["unsafe_navigations"].append(urlparse(page.url).scheme or "unknown")
            page.goto(origin + "/", wait_until="domcontentloaded", timeout=4000)
            return False
        return True

    try:
        with sync_playwright() as playwright:
            executable = getattr(playwright.chromium, "executable_path", "")
            if not executable or not Path(executable).is_file():
                return BrowserAcceptance("unavailable", False,
                                         "Playwright's Chromium browser is missing; browser behavior remains unverified.")
            check_cancelled()
            browser = playwright.chromium.launch(
                headless=True,
                args=["--disable-background-networking", "--disable-component-update",
                      "--disable-default-apps", "--disable-extensions", "--no-first-run"],
                timeout=8000,
            )
            context = browser.new_context(
                viewport={"width": 1280, "height": 820},
                accept_downloads=False,
                service_workers="block",
                java_script_enabled=True,
                ignore_https_errors=False,
            )

            def guard(route):
                if _same_origin(route.request.url, origin):
                    route.continue_()
                else:
                    results["blocked_external_requests"] += 1
                    route.abort()

            context.route("**/*", guard)
            if hasattr(context, "route_web_socket"):
                def guard_socket(socket_route):
                    socket_url = getattr(socket_route, "url", "")
                    if _same_origin(socket_url, origin):
                        socket_route.connect_to_server()
                    else:
                        results["blocked_external_requests"] += 1
                        socket_route.close()
                context.route_web_socket("**/*", guard_socket)

            page = context.new_page()
            page.set_default_timeout(2500)
            page.on("pageerror", lambda error: page_errors.append(str(error)[:500]))
            page.on("response", lambda response: results["http_errors"].append(
                {"url": response.url[:300], "status": response.status})
                if _same_origin(response.url, origin) and response.status >= 400 else None)
            response = page.goto(origin + "/", wait_until="domcontentloaded",
                                 timeout=min(timeout_seconds * 1000, 10000))
            page.wait_for_timeout(250)
            safe_landing = recover_unsafe_navigation(page)
            results["page_load"] = bool(safe_landing and response and 200 <= response.status < 400)
            results["http_status"] = int(response.status) if response else None
            results["title"] = page.title()[:200]
            results["content_chars"] = len(page.locator("body").inner_text(timeout=2500).strip())
            results["runtime_errors"] = page_errors[:30]

            # Check same-origin links without clicking unknown external links.
            links = page.locator("a[href]")
            link_count = min(links.count(), MAX_LINKS)
            seen = set()
            for i in range(link_count):
                check_cancelled()
                href = links.nth(i).get_attribute("href") or ""
                target = urljoin(page.url, href)
                parsed = urlparse(target)
                if parsed.scheme not in ("http", "https"):
                    continue
                if not _same_origin(target, origin):
                    continue
                if parsed.fragment and (not parsed.path or parsed.path == urlparse(page.url).path):
                    exists = page.evaluate("fragment => !!document.getElementById(fragment)", parsed.fragment)
                    if not exists:
                        results["internal_links"].append({"url": target, "status": 404,
                                                          "error": "missing_fragment"})
                    continue
                normalized = parsed._replace(fragment="").geturl()
                if normalized in seen:
                    continue
                seen.add(normalized)
                try:
                    check_cancelled()
                    probe = context.new_page()
                    try:
                        link_response = probe.goto(normalized, wait_until="domcontentloaded", timeout=2500)
                        nav_ok = _same_origin(probe.url, origin)
                        results["internal_links"].append({
                            "url": normalized,
                            "status": int(link_response.status) if link_response else 0,
                            "navigated": nav_ok,
                            "content_chars": len(probe.locator("body").inner_text(timeout=1000).strip())
                            if nav_ok else 0,
                        })
                    finally:
                        probe.close()
                except Exception as exc:
                    results["internal_links"].append({"url": normalized, "error": type(exc).__name__})

            # Try benign buttons in an isolated context. Submitting, account,
            # purchase, destructive, or message-sending controls are skipped.
            buttons = page.locator("button, [role=button], input[type=button], input[type=submit]")
            button_count = min(buttons.count(), MAX_BUTTONS)
            for i in range(button_count):
                check_cancelled()
                button = buttons.nth(i)
                try:
                    if not button.is_visible() or not button.is_enabled():
                        continue
                    label = " ".join((button.inner_text(timeout=400) or "").split())[:100]
                    if not label:
                        label = button.get_attribute("aria-label") or button.get_attribute("value") or ""
                    if (_SENSITIVE_ACTION.search(label) or
                            (button.get_attribute("type") or "").lower() == "submit"):
                        results["buttons"].append({"label": label[:100], "status": "skipped_sensitive"})
                        continue
                    before_url = page.url
                    before = page.locator("body").inner_text(timeout=500)[:4000]
                    button.click(timeout=1500)
                    page.wait_for_timeout(150)
                    if not recover_unsafe_navigation(page):
                        results["buttons"].append({"label": label[:100], "status": "unsafe_navigation_blocked"})
                        continue
                    after = page.locator("body").inner_text(timeout=500)[:4000]
                    results["buttons"].append({
                        "label": label[:100],
                        "status": "changed" if before != after or before_url != page.url else "no_visible_change",
                    })
                    page.goto(origin + "/", wait_until="domcontentloaded", timeout=4000)
                except PlaywrightTimeout:
                    results["buttons"].append({"status": "timed_out"})
                    try:
                        recover_unsafe_navigation(page)
                        page.goto(origin + "/", wait_until="domcontentloaded", timeout=4000)
                    except Exception:
                        pass
                except Exception as exc:
                    results["buttons"].append({"status": "error", "error": type(exc).__name__})
                    try:
                        recover_unsafe_navigation(page)
                    except Exception:
                        pass

            # Exercise safe local form handlers with synthetic values. A
            # capture listener prevents all default submission/network effects
            # while allowing the app's own submit handlers to run.
            forms = page.locator("form")
            for i in range(min(forms.count(), MAX_FORMS)):
                check_cancelled()
                form = forms.nth(i)
                action = urljoin(page.url, form.get_attribute("action") or page.url)
                if not _same_origin(action, origin):
                    results["forms"].append({"status": "skipped_external_action"})
                    continue
                fields = form.locator("input:not([type=hidden]):not([type=password]):not([type=file]), textarea, select")
                if fields.count() > 20:
                    results["forms"].append({"status": "skipped_too_many_fields"})
                    continue
                try:
                    for j in range(fields.count()):
                        item = fields.nth(j)
                        if not item.is_visible() or not item.is_enabled():
                            continue
                        tag = item.evaluate("el => el.tagName.toLowerCase()")
                        kind = (item.get_attribute("type") or "text").lower()
                        if tag == "select":
                            option = item.locator("option:not([disabled])").first
                            if option.count():
                                item.select_option(value=option.get_attribute("value") or "")
                        elif kind in ("checkbox", "radio"):
                            if not item.is_checked():
                                item.check()
                        else:
                            value = ("tester@example.invalid" if kind == "email" else
                                     "https://example.invalid" if kind == "url" else
                                     "0123456789" if kind == "tel" else "Thozha browser test")
                            item.fill(value)
                    form.evaluate("""form => {
                        window.__thozhaSubmitObserved = false;
                        window.addEventListener('submit', e => {
                          if (e.target === form) { window.__thozhaSubmitObserved = true; e.preventDefault(); }
                        }, {capture:true, once:true});
                        const submit = form.querySelector('button[type=submit],input[type=submit]');
                        if (form.checkValidity()) {
                          if (form.requestSubmit) form.requestSubmit(submit || undefined);
                          else form.dispatchEvent(new Event('submit', {bubbles:true,cancelable:true}));
                        }
                    }""")
                    page.wait_for_timeout(150)
                    if not recover_unsafe_navigation(page):
                        results["forms"].append({"status": "unsafe_navigation_blocked"})
                        continue
                    observed = bool(page.evaluate("window.__thozhaSubmitObserved === true"))
                    results["forms"].append({"status": "submit_event_observed" if observed else "invalid_or_no_submit_event"})
                    page.goto(origin + "/", wait_until="domcontentloaded", timeout=4000)
                except Exception as exc:
                    results["forms"].append({"status": "error", "error": type(exc).__name__})
                    try:
                        recover_unsafe_navigation(page)
                        page.goto(origin + "/", wait_until="domcontentloaded", timeout=4000)
                    except Exception:
                        pass

            # Basic label/alt checks and mobile overflow measurement.
            results["accessibility"] = page.evaluate("""() => ({
              imagesMissingAlt: [...document.images].filter(x => !x.hasAttribute('alt')).length,
              buttonsMissingName: [...document.querySelectorAll('button,[role=button]')]
                .filter(x => !(x.innerText || x.getAttribute('aria-label') || x.getAttribute('title') || '').trim()).length,
              inputsMissingName: [...document.querySelectorAll('input:not([type=hidden]),textarea,select')]
                .filter(x => !(x.labels?.length || x.getAttribute('aria-label') || x.getAttribute('aria-labelledby'))).length
            })""")
            page.set_viewport_size({"width": 360, "height": 780})
            check_cancelled()
            page.goto(origin + "/", wait_until="domcontentloaded", timeout=4000)
            if not recover_unsafe_navigation(page):
                raise RuntimeError("the page left the local preview origin")
            results["responsive"]["mobile"] = page.evaluate(
                "({width: innerWidth, scrollWidth: document.documentElement.scrollWidth, height: innerHeight})")
            mobile_path = artifact_root / "mobile.png"
            page.screenshot(path=str(mobile_path), full_page=False, timeout=3000)
            screenshots.append(str(mobile_path))
            if mobile_path.stat().st_size > 6 * 1024 * 1024:
                mobile_path.unlink(missing_ok=True)
                screenshots.remove(str(mobile_path))
            page.set_viewport_size({"width": 1280, "height": 820})
            check_cancelled()
            page.goto(origin + "/", wait_until="domcontentloaded", timeout=4000)
            if not recover_unsafe_navigation(page):
                raise RuntimeError("the page left the local preview origin")
            results["responsive"]["desktop"] = page.evaluate(
                "({width: innerWidth, scrollWidth: document.documentElement.scrollWidth, height: innerHeight})")
            desktop_path = artifact_root / "desktop.png"
            page.screenshot(path=str(desktop_path), full_page=False, timeout=3000)
            screenshots.append(str(desktop_path))
            if desktop_path.stat().st_size > 6 * 1024 * 1024:
                desktop_path.unlink(missing_ok=True)
                screenshots.remove(str(desktop_path))
            results["runtime_errors"] = page_errors[:30]
            context.close()
    except Exception as exc:
        results["fatal_error"] = ("cancelled" if isinstance(exc, InterruptedError) else type(exc).__name__)
    finally:
        if browser is not None:
            try:
                browser.close()
            except Exception:
                pass
        server.shutdown()
        server.server_close()
        thread.join(timeout=1.0)

    broken_links = [x for x in results["internal_links"]
                    if x.get("error") or int(x.get("status", 0)) >= 400]
    mobile = results["responsive"].get("mobile", {})
    desktop = results["responsive"].get("desktop", {})
    has_overflow = any(bool(view and view.get("scrollWidth", 0) > view.get("width", 0) + 1)
                       for view in (mobile, desktop))
    accessibility = results.get("accessibility", {})
    unnamed_controls = (accessibility.get("buttonsMissingName", 0)
                        + accessibility.get("inputsMissingName", 0))
    passed = bool(results["page_load"] and results.get("content_chars", 0) > 0
                  and not results["runtime_errors"] and not results["http_errors"]
                  and not results["unsafe_navigations"] and not broken_links and not has_overflow
                  and not unnamed_controls
                  and not results.get("fatal_error"))
    summary = ("Browser smoke acceptance passed in a fresh headless context." if passed else
               "Browser smoke acceptance was cancelled." if results.get("fatal_error") == "cancelled" else
               "Browser smoke acceptance did not pass; inspect the bounded report for failures.")
    report = {
        "schema": 1, "status": "passed" if passed else "failed", "summary": summary,
        "checks": results, "screenshots": screenshots,
        "limitations": ["No OS-level network sandbox is applied; browser HTTP/WebSocket requests are intercepted.",
                        "Accessibility checks are a limited smoke check, not a WCAG audit.",
                        "No authenticated pages, external services, or user browser profiles are used."],
    }
    report_path = artifact_root / "report.json"
    report_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    try:
        report_path.chmod(0o600)
        for path in screenshots:
            Path(path).chmod(0o600)
    except OSError:
        pass
    status = "cancelled" if results.get("fatal_error") == "cancelled" else "passed" if passed else "failed"
    return BrowserAcceptance(status, passed, summary, origin,
                             str(report_path), tuple(screenshots), results)


def verify_static_site(site_root: Path, *, timeout_seconds: int = MAX_RUNTIME_SECONDS,
                       artifact_root: Path | None = None,
                       cancel_event: threading.Event | None = None) -> BrowserAcceptance:
    """Run the headless browser in a bounded process with a disposable home."""
    try:
        root = _safe_root(Path(site_root))
        timeout = max(10, min(MAX_RUNTIME_SECONDS, int(timeout_seconds)))
        out = (Path(artifact_root).expanduser() if artifact_root is not None else
               root.parent / ".thozha-browser-acceptance" / root.name)
        if out.is_symlink():
            raise ValueError("browser evidence path must not contain symbolic links")
        out = out.resolve(strict=False)
        out.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        out.mkdir(mode=0o700, exist_ok=True)
        out.chmod(0o700)
    except Exception as exc:
        return BrowserAcceptance("unavailable", False,
                                 f"Browser acceptance workspace unavailable ({type(exc).__name__}).")
    if cancel_event is not None and cancel_event.is_set():
        return BrowserAcceptance("cancelled", False, "Browser acceptance was cancelled.")

    repo_root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="thozha-browser-home-") as temp_home:
        Path(temp_home).chmod(0o700)
        safe_paths = [str(repo_root)]
        for entry in sys.path:
            try:
                path = Path(entry or os.getcwd()).resolve()
                if path.is_dir() and ".codex" not in path.parts and str(path) not in safe_paths:
                    safe_paths.append(str(path))
            except OSError:
                continue
        browser_cache = os.environ.get("PLAYWRIGHT_BROWSERS_PATH", "")
        if not browser_cache:
            default_cache = (Path.home() / "Library" / "Caches" / "ms-playwright"
                             if sys.platform == "darwin" else Path.home() / ".cache" / "ms-playwright")
            if default_cache.is_dir():
                browser_cache = str(default_cache)
        env = {
            "PATH": os.environ.get("PATH", os.defpath), "HOME": temp_home,
            "TMPDIR": temp_home, "TEMP": temp_home, "TMP": temp_home,
            "LANG": "C.UTF-8", "PYTHONPATH": os.pathsep.join(safe_paths),
            "PYTHONDONTWRITEBYTECODE": "1", "PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD": "1",
            "DEBUG": "",
        }
        if browser_cache:
            env["PLAYWRIGHT_BROWSERS_PATH"] = browser_cache
        command = [sys.executable, "-m", "core.browser_acceptance", "--worker",
                   str(root), str(out), str(timeout)]
        try:
            proc = subprocess.Popen(command, cwd=str(repo_root), env=env,
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, start_new_session=(os.name != "nt"),
                                    bufsize=0)
        except OSError as exc:
            return BrowserAcceptance("unavailable", False,
                                     f"Browser worker could not start ({type(exc).__name__}).")
        output = bytearray()
        overflow = threading.Event()

        def drain_output():
            try:
                while proc.stdout:
                    chunk = proc.stdout.read(8192)
                    if not chunk:
                        break
                    if len(output) + len(chunk) > 256 * 1024:
                        overflow.set()
                        return
                    output.extend(chunk)
            except (OSError, ValueError):
                overflow.set()

        reader = threading.Thread(target=drain_output, name="thozha-browser-output", daemon=True)
        reader.start()
        started = time.monotonic()
        cancelled = False
        timed_out = False
        while proc.poll() is None:
            if cancel_event is not None and cancel_event.is_set():
                cancelled = True
            if cancelled or overflow.is_set() or time.monotonic() - started > timeout + 8:
                timed_out = not cancelled and not overflow.is_set()
                try:
                    if os.name == "nt":
                        proc.kill()
                    else:
                        os.killpg(proc.pid, signal.SIGTERM)
                except OSError:
                    pass
                try:
                    proc.wait(timeout=1.5)
                except subprocess.TimeoutExpired:
                    try:
                        if os.name == "nt":
                            proc.kill()
                        else:
                            os.killpg(proc.pid, signal.SIGKILL)
                    except OSError:
                        pass
                    try:
                        proc.wait(timeout=1.0)
                    except subprocess.TimeoutExpired:
                        pass
                break
            time.sleep(0.05)
        reader.join(timeout=1.0)
        try:
            proc.stdout.close()
        except Exception:
            pass
        if cancelled:
            return BrowserAcceptance("cancelled", False, "Browser acceptance was cancelled.")
        if timed_out:
            return BrowserAcceptance("failed", False,
                                     "Browser worker exceeded its bounded runtime and was stopped.")
        if overflow.is_set():
            return BrowserAcceptance("failed", False, "Browser worker output exceeded its safety limit.")
        for line in reversed(output.decode("utf-8", errors="replace").splitlines()):
            try:
                value = json.loads(line)
                return BrowserAcceptance(
                    str(value.get("status") or "failed"), bool(value.get("passed")),
                    str(value.get("summary") or "Browser worker returned no summary."),
                    str(value.get("preview_url") or ""), str(value.get("report_path") or ""),
                    tuple(str(x) for x in value.get("screenshots", [])),
                    value.get("checks") if isinstance(value.get("checks"), dict) else {},
                )
            except (json.JSONDecodeError, TypeError):
                continue
        return BrowserAcceptance("unavailable", False,
                                 "Browser worker returned no structured result; browser behavior remains unverified.")


def _set_worker_limits() -> None:
    try:
        import resource
        resource.setrlimit(resource.RLIMIT_CPU, (55, 55))
        resource.setrlimit(resource.RLIMIT_FSIZE, (12 * 1024 * 1024, 12 * 1024 * 1024))
        resource.setrlimit(resource.RLIMIT_NOFILE, (128, 128))
        if hasattr(resource, "RLIMIT_CORE"):
            resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    except (ImportError, OSError, ValueError):
        pass


def _worker_main(argv: list[str]) -> int:
    if len(argv) != 3:
        return 2
    try:
        _set_worker_limits()
        result = _worker(Path(argv[0]), Path(argv[1]), int(argv[2]))
        print(json.dumps(asdict(result), ensure_ascii=False))
        return 0 if result.passed else 1
    except Exception as exc:
        print(json.dumps(asdict(BrowserAcceptance(
            "unavailable", False, f"Browser worker failed ({type(exc).__name__})."))))
        return 2


if __name__ == "__main__" and len(sys.argv) >= 2 and sys.argv[1] == "--worker":
    raise SystemExit(_worker_main(sys.argv[2:]))

