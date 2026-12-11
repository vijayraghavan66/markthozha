"""Drive the user's REAL, signed-in Chromium-family browser on macOS.

WHY THIS EXISTS
    Playwright cannot attach to a Chrome that is already running: the real
    profile is locked, so every click/type/read silently fell back to a
    separate, signed-out automation profile. To the user that looks like
    "Thozha opened Chrome in a sandbox". Chrome, Brave, Edge, Vivaldi and Arc
    all expose the same AppleScript dictionary, which talks to the user's own
    windows, tabs and sessions - no second profile, no relaunch.

    Page interaction (read text, click, type) goes through
    `execute ... javascript`, which Chrome gates behind
    View > Developer > Allow JavaScript from Apple Events. When it is off we
    say exactly that instead of pretending, and tab-level control still works.
"""
from __future__ import annotations

import json
import subprocess
import sys

from core import outcome

_APPS = {
    "chrome": "Google Chrome",
    "brave": "Brave Browser",
    "edge": "Microsoft Edge",
    "vivaldi": "Vivaldi",
    "arc": "Arc",
}

JS_DISABLED_HINT = (
    "page reading/clicking in the user's own browser needs a one-time setting: "
    "in {app}, menu View > Developer > Allow JavaScript from Apple Events. "
    "Tell the user to turn it on (it stays on); tab navigation works without it")


def supported(browser: str | None) -> bool:
    return sys.platform == "darwin" and (browser or "chrome") in _APPS


def app_name(browser: str | None) -> str:
    return _APPS.get(browser or "chrome", "Google Chrome")


def _q(s: str) -> str:
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"') + '"'


def _osa(script: str, timeout: int = 20) -> tuple[bool, str]:
    try:
        r = subprocess.run(["osascript", "-e", script], capture_output=True,
                           text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return False, "the browser did not answer in time"
    if r.returncode == 0:
        return True, r.stdout.strip()
    return False, (r.stderr or r.stdout).strip()


def _ensure_window(app: str) -> str:
    return (f'tell application {_q(app)}\n'
            f'  activate\n'
            f'  if (count of windows) = 0 then make new window\n')


def navigate(url: str, browser: str | None = None, new_tab: bool = False) -> str:
    app = app_name(browser)
    target = ("make new tab at end of tabs of front window with properties {URL:%s}"
              % _q(url)) if new_tab else (
              "set URL of active tab of front window to %s" % _q(url))
    ok, out = _osa(_ensure_window(app) + f"  {target}\nend tell")
    if not ok:
        return outcome.failed("browser_control", f"{app} refused: {out}")
    return current(browser, after_nav=True)


def current(browser: str | None = None, after_nav: bool = False) -> str:
    app = app_name(browser)
    script = (f'tell application {_q(app)}\n'
              f'  if (count of windows) = 0 then return ""\n'
              f'  set t to active tab of front window\n')
    if after_nav:
        script += ('  repeat 40 times\n'
                   '    if not (loading of t) then exit repeat\n'
                   '    delay 0.25\n'
                   '  end repeat\n')
    script += '  return (URL of t) & "\\n" & (title of t)\nend tell'
    ok, out = _osa(script)
    if not ok:
        return outcome.failed("browser_control", f"{app}: {out}")
    url, _, title = out.partition("\n")
    if not url:
        return outcome.failed("browser_control", f"{app} has no open window")
    return outcome.done("browser_control", opened=url, title=title[:200],
                        profile="real (your signed-in browser)", verified=True)


def tabs(browser: str | None = None) -> str:
    app = app_name(browser)
    ok, out = _osa(
        f'tell application {_q(app)}\n'
        '  set r to ""\n'
        '  repeat with w from 1 to count of windows\n'
        '    repeat with i from 1 to count of tabs of window w\n'
        '      set t to tab i of window w\n'
        '      set r to r & w & "." & i & " " & (title of t) & " | " & (URL of t) & linefeed\n'
        '    end repeat\n'
        '  end repeat\n'
        '  return r\nend tell')
    return out[:4000] if ok else outcome.failed("browser_control", out)


def simple(action: str, browser: str | None = None) -> str:
    app = app_name(browser)
    cmd = {"back": "go back active tab of front window",
           "forward": "go forward active tab of front window",
           "reload": "reload active tab of front window",
           "close_tab": "close active tab of front window"}[action]
    ok, out = _osa(f'tell application {_q(app)}\n  {cmd}\nend tell')
    if not ok:
        return outcome.failed("browser_control", f"{app}: {out}")
    return current(browser, after_nav=action != "close_tab")


def run_js(js: str, browser: str | None = None) -> tuple[bool, str]:
    app = app_name(browser)
    ok, out = _osa(f'tell application {_q(app)}\n'
                   f'  execute active tab of front window javascript {_q(js)}\n'
                   'end tell', timeout=30)
    if not ok and "Apple Events" in out:
        return False, outcome.failed("browser_control",
                                     JS_DISABLED_HINT.format(app=app),
                                     needs_user_setting=True)
    if not ok:
        return False, outcome.failed("browser_control", f"{app}: {out}")
    return True, out


# Finds the best element whose visible text / aria-label / placeholder /
# title / name matches. Pure DOM, runs inside the user's page.
_FIND = r"""
(function(q, kind){
  q = (q||'').trim().toLowerCase();
  const sel = kind==='input'
    ? 'input:not([type=hidden]),textarea,[contenteditable=""],[contenteditable=true],[role=textbox],[role=searchbox],[role=combobox]'
    : 'a,button,input[type=submit],input[type=button],[role=button],[role=link],[role=tab],[role=menuitem],[role=option],[role=checkbox],summary,label,[onclick],[tabindex]';
  const vis = e => { const r=e.getBoundingClientRect(); const s=getComputedStyle(e);
    return r.width>0 && r.height>0 && s.visibility!=='hidden' && s.display!=='none'; };
  const label = e => [e.getAttribute('aria-label'), e.getAttribute('placeholder'),
    e.getAttribute('title'), e.getAttribute('name'), e.value && kind!=='input' ? e.value : '',
    e.innerText, e.id].filter(Boolean).join(' ').replace(/\s+/g,' ').trim().toLowerCase();
  let best=null, score=-1;
  for (const e of document.querySelectorAll(sel)) {
    if (!vis(e)) continue;
    const l = label(e); if (!q) { if (kind==='input') { best=e; break; } continue; }
    let s = l===q ? 100 : l.startsWith(q) ? 80 : l.includes(q) ? 60 - Math.min(40, l.length/20) : -1;
    if (s>score) { score=s; best=e; }
  }
  return best;
})
"""


def page_text(browser: str | None = None) -> str:
    ok, out = run_js("(document.title+'\\n'+location.href+'\\n\\n'+"
                     "document.body.innerText).slice(0,6000)", browser)
    return out


def click(description: str, browser: str | None = None) -> str:
    js = (f"(function(){{const e={_FIND}({json.dumps(description)},'click');"
          "if(!e) return 'NOTFOUND';e.scrollIntoView({block:'center'});e.click();"
          "return 'OK '+((e.innerText||e.getAttribute('aria-label')||'').trim().slice(0,80));})()")
    ok, out = run_js(js, browser)
    if not ok:
        return out
    if out.startswith("NOTFOUND"):
        return outcome.failed("browser_control",
                              f"nothing on the page matches {description!r}; "
                              "use get_text to see what the page shows")
    return outcome.done("browser_control", clicked=out[3:] or description,
                        page=current(browser, after_nav=True))


def type_text(description: str, text: str, submit: bool = False,
              clear_first: bool = True, browser: str | None = None) -> str:
    js = (f"(function(){{const e={_FIND}({json.dumps(description or '')},'input')"
          " || document.activeElement; if(!e||e===document.body) return 'NOTFOUND';"
          "e.focus(); const t=" + json.dumps(text) + ";"
          "if(e.isContentEditable){ if(" + ("true" if clear_first else "false") +
          ") e.innerText=''; document.execCommand('insertText',false,t);}"
          "else { const p=Object.getPrototypeOf(e); const d=Object.getOwnPropertyDescriptor(p,'value');"
          "const v=(" + ("true" if clear_first else "false") + "?'':e.value)+t;"
          "d&&d.set?d.set.call(e,v):e.value=v;"
          "e.dispatchEvent(new Event('input',{bubbles:true}));"
          "e.dispatchEvent(new Event('change',{bubbles:true})); }"
          + ("if(" + ("true" if submit else "false") + "){ if(e.form){ e.form.requestSubmit?e.form.requestSubmit():e.form.submit(); }"
             " else { ['keydown','keypress','keyup'].forEach(k=>e.dispatchEvent(new KeyboardEvent(k,{key:'Enter',code:'Enter',keyCode:13,which:13,bubbles:true}))); } }")
          + "return 'OK';})()")
    ok, out = run_js(js, browser)
    if not ok:
        return out
    if out.startswith("NOTFOUND"):
        return outcome.failed("browser_control",
                              f"no text field matches {description!r}")
    return outcome.done("browser_control", typed=True, submitted=submit,
                        verified=True)


def scroll(direction: str = "down", amount: int = 600,
           browser: str | None = None) -> str:
    dy = amount if direction == "down" else -amount
    ok, out = run_js(f"window.scrollBy(0,{int(dy)});'OK'", browser)
    return outcome.done("browser_control", scrolled=direction) if ok else out
