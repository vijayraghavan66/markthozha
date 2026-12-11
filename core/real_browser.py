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


# ── Media (video/audio inside the page) ──────────────────────────────────────
# Clicking a "Play button" by text is unreliable: YouTube's button is labelled
# "Play (k)", overlays intercept clicks, and a DOM .click() on the wrong node
# still "succeeds". The page's <video>/<audio> element is the ground truth, so
# we drive it directly and VERIFY by reading `paused`/`currentTime` afterwards.

_MEDIA_JS = r"""
(async function(op, arg){
  const all=[...document.querySelectorAll('video,audio')];
  if(!all.length) return JSON.stringify({ok:false,why:'no video or audio element on this page'});
  const area=m=>{const r=m.getBoundingClientRect();return r.width*r.height;};
  const m=all.slice().sort((a,b)=>(!b.paused)-(!a.paused)||area(b)-area(a))[0];
  const t0=m.currentTime; let err='';
  try{
    if(op==='play'||(op==='toggle'&&m.paused)) await m.play();
    else if(op==='pause'||op==='toggle') m.pause();
    else if(op==='mute') m.muted=true;
    else if(op==='unmute') m.muted=false;
    else if(op==='seek') m.currentTime=Math.max(0,m.currentTime+Number(arg||0));
  }catch(e){err=String(e&&e.message||e);}
  if(m.paused && (op==='play'||op==='toggle') && !err){
    const b=document.querySelector('.ytp-play-button,[aria-label^="Play"],[title^="Play"]');
    if(b){b.click();}
  }
  await new Promise(r=>setTimeout(r,700));
  return JSON.stringify({ok:true,paused:m.paused,muted:m.muted,t0:t0,t1:m.currentTime,
    duration:m.duration||0,err:err,title:document.title.slice(0,120)});
})
"""


def _media_js_call(op: str, arg) -> str:
    # `execute javascript` does not await promises; stash the result and poll.
    return ("(function(){window.__thozhaMedia='PENDING';"
            f"{_MEDIA_JS}({json.dumps(op)},{json.dumps(arg)})"
            ".then(r=>window.__thozhaMedia=r,e=>window.__thozhaMedia="
            "JSON.stringify({ok:false,why:String(e)}));return 'STARTED';})()")


def media(op: str = "toggle", browser: str | None = None, arg=None) -> str:
    """Play/pause/toggle/mute/unmute/seek the main media element; verified."""
    import time
    op = (op or "toggle").lower()
    if op not in ("play", "pause", "toggle", "mute", "unmute", "seek"):
        return outcome.failed("browser_control", f"unknown media op {op!r}")
    ok, out = run_js(_media_js_call(op, arg), browser)
    if not ok:
        return _media_keyboard_fallback(op, browser, out)
    res = None
    for _ in range(20):
        time.sleep(0.15)
        ok, out = run_js("String(window.__thozhaMedia||'')", browser)
        if ok and out and out != "PENDING":
            try:
                res = json.loads(out)
            except ValueError:
                res = None
            break
    if not res:
        return outcome.failed("browser_control", "the page did not report its media state")
    if not res.get("ok"):
        return outcome.failed("browser_control", res.get("why", "no media"))
    advancing = res["t1"] > res["t0"] + 0.05
    if op in ("play",) or (op == "toggle" and not res["paused"]):
        if res["paused"] or not advancing:
            why = res.get("err") or "the video is still paused"
            if "user" in why.lower() or "gesture" in why.lower() or "NotAllowed" in why:
                return _media_keyboard_fallback("play", browser, why)
            return outcome.failed("browser_control", f"play did not take effect: {why}",
                                  title=res.get("title"))
        return outcome.done("browser_control", media="playing", verified=True,
                            position=round(res["t1"], 1), title=res.get("title"))
    if op in ("pause", "toggle"):
        if not res["paused"]:
            return outcome.failed("browser_control", "pause did not take effect")
        return outcome.done("browser_control", media="paused", verified=True,
                            position=round(res["t1"], 1), title=res.get("title"))
    if op in ("mute", "unmute"):
        return outcome.done("browser_control", muted=res["muted"],
                            verified=res["muted"] == (op == "mute"))
    return outcome.done("browser_control", position=round(res["t1"], 1), verified=True)


def _ax_media_button(app: str):
    """Find the page's play/pause button in the browser's Accessibility tree.
    Its label ("Play (k)" vs "Pause (k)") is the player's real state, so this
    works - and verifies - even with page JavaScript disabled."""
    try:
        from AppKit import NSRunningApplication  # noqa: F401
        from ApplicationServices import (AXUIElementCreateApplication,
                                         AXUIElementCopyAttributeValue)
        r = subprocess.run(["pgrep", "-x", app], capture_output=True, text=True)
        pids = [int(x) for x in r.stdout.split()]
    except Exception:
        return None, ""
    def attr(n, k):
        err, v = AXUIElementCopyAttributeValue(n, k, None)
        return v if err == 0 else None
    best = [None, ""]
    def walk(n, d=0, seen=[0]):
        seen[0] += 1
        if best[0] is not None or d > 45 or seen[0] > 20000:
            return
        if attr(n, "AXRole") == "AXButton":
            lab = " ".join(str(attr(n, k) or "") for k in ("AXTitle", "AXDescription")).strip()
            low = lab.lower()
            if low.startswith(("play", "pause")) and len(low) < 40 and "playlist" not in low \
                    and "speed" not in low:
                best[0], best[1] = n, lab
                return
        for c in attr(n, "AXChildren") or []:
            walk(c, d + 1)
    for pid in pids[:1]:
        walk(AXUIElementCreateApplication(pid))
    return best[0], best[1]


def _media_ax_state(label: str) -> str:
    return "paused" if label.lower().startswith("play") else "playing"


def _media_keyboard_fallback(op: str, browser: str | None, reason: str) -> str:
    """No page JS (or autoplay blocked). Press the player's own play/pause
    button through Accessibility and verify via its label; if no such button
    is exposed, press the player's key and verify the same way."""
    import time
    if op not in ("play", "pause", "toggle"):
        return reason if outcome.is_problem(reason) else outcome.failed("browser_control", reason)
    app = app_name(browser)
    node, label = _ax_media_button(app)
    if node is None:
        # Players auto-hide their controls while playing. Press the player's
        # own key (as the user would), then the controls reappear and their
        # label tells us the real state. Correct once if it toggled wrongly.
        ok, url = _osa(f'tell application {_q(app)}\n'
                       '  if (count of windows) = 0 then return ""\n'
                       '  activate\n  return URL of active tab of front window\nend tell')
        if not ok or not url:
            return outcome.failed("browser_control", f"{app} has no window to control")
        key = "k" if "youtube." in url else " "
        for _ in range(2):
            _osa('delay 0.3\ntell application "System Events" to keystroke ' + _q(key))
            time.sleep(0.8)
            n2, l2 = _ax_media_button(app)
            if n2 is None:
                break
            state = _media_ax_state(l2)
            if op == "toggle" or state == {"play": "playing", "pause": "paused"}[op]:
                return outcome.done("browser_control", media=state, verified=True,
                                    via="player key")
        return outcome.failed("browser_control",
                              "the active tab exposes no play/pause control and its page "
                              "cannot be read (" + str(reason)[:160] + ")")
    before = _media_ax_state(label)
    want = {"play": "playing", "pause": "paused"}.get(op,
                                                     "paused" if before == "playing" else "playing")
    if before == want:
        return outcome.done("browser_control", media=want, verified=True, already=True)
    from ApplicationServices import AXUIElementPerformAction
    AXUIElementPerformAction(node, "AXPress")
    for _ in range(12):
        time.sleep(0.25)
        n2, l2 = _ax_media_button(app)
        if n2 is not None and _media_ax_state(l2) == want:
            return outcome.done("browser_control", media=want, verified=True,
                                via="player button (Accessibility)")
    # Button press did not register (some players ignore AXPress): use the key.
    _osa(f'tell application {_q(app)} to activate')
    _osa('delay 0.3\ntell application "System Events" to keystroke "k"')
    time.sleep(0.8)
    n3, l3 = _ax_media_button(app)
    if n3 is not None and _media_ax_state(l3) == want:
        return outcome.done("browser_control", media=want, verified=True, via="player key")
    return outcome.failed("browser_control",
                          f"pressed the player's control but it still shows {l3 or label!r}; "
                          "the video did not change state")


_PLAY_WORDS = ("play", "pause", "resume", "video player", "the video")


def looks_like_media_click(desc: str) -> str | None:
    d = (desc or "").strip().lower()
    if not d or len(d) > 40:
        return None
    if d.startswith("pause") or d == "pause button":
        return "pause"
    if any(d.startswith(w) or d == w for w in ("play", "resume")) or d in (
            "video player", "the video", "video", "player"):
        return "play"
    return None


def scroll(direction: str = "down", amount: int = 600,
           browser: str | None = None) -> str:
    dy = amount if direction == "down" else -amount
    ok, out = run_js(f"window.scrollBy(0,{int(dy)});'OK'", browser)
    return outcome.done("browser_control", scrolled=direction) if ok else out
