# Browser execution research — identity, effect proof, frames, privacy

Read-only inspection; nothing installed or driven. Claims are **verified by reading the cited file** unless
marked *(unverified)*.

| Source | Revision | License |
|---|---|---|
| browser-use | `b9e1469` | MIT |
| browserbase/stagehand | `51350c7` | MIT |

Thozha baseline: `browser-extension/src/{content,service-worker,protocol}.js` (v0.1.6), `manifest.json`,
`ThozhaCore/BrowserExtensionEnvironment.swift`, `BrowserCommandBroker.swift`, `BrowserPrivacyPolicy.swift`,
`ThozhaCore/Objective.swift`.

## Matrix

| Concern | browser-use | Stagehand | Thozha today | Delta |
|---|---|---|---|---|
| Element identity | Chrome `backendDOMNodeId`, printed `[id]`, valid in every CDP DOM call (`ax.py:96-99,546,600-609`) | XPath/role chain resolved to `backendDOMNodeId` (`frameChainResolver.ts:261-262`) | observation-local `d0…dN`, reset each observe (`content.js:54-58,88`) | ids not comparable across looks |
| New-element marking | `*` prefix vs previous print (`ax.py:603`) | none | none | planner cannot see “what appeared” |
| Invalidation | CDP `No node with given id found`; detached/disabled/hidden/covered refusal (`ax.py:199-216,702-755`) | resolve fails → retry/locator timeout | `observationToken` + role/label recheck (`content.js:132-139`) | no TTL |
| Post-action snapshot | AX tree + visible text + frames after quiet settle (`ax.py:461-486,488-666`) | auto-wait *(unverified)* | re-inject + observe, no settle (`service-worker.js:119-133`) | reads half-built page |
| Effect proof | URL/title/doc/mutation/input counters; prints `navigated/changed/no change` (`ax.py:105-170,790-801`) | not inspected *(unverified)* | `stateChanged` = clicked element only (`content.js:122-127,169`); Swift ignores it and trusts `dispatched` (`BrowserExtensionEnvironment.swift:173,201`) | dispatch = success |
| Semantic locator | none (numeric ids) | `get_by_role(role,name,exact,…)`, `get_by_text`, `filter`, `nth` (`locator.py:216-271`) | exact/prefix label, ambiguity refused (`Objective.swift:1051-1090`) | no ordinal/substring |
| Frames / shadow | same-process frames captured + labelled; cross-origin excluded (`ax.py:105-108,461-486,620-621`) | shadow-piercing CSS (`selectors.ts:6-58`); frame chains + 1200 ms readiness (`frameChainResolver.ts:102-147`, `frame-locator.test.ts:60-90`) | top frame only, no `allFrames`, no shadow walk (`manifest.json`, `service-worker.js:120`, `content.js:59`) | iframe pages invisible |
| Cancel / reconnect | task cancel + process-group kill; `browser_gone` ends run (`loop.py:199-200`) | n/a | cancel queued, not in-flight (`BrowserCommandBroker.swift:100-116`, `service-worker.js:181,226`); 30 s timeout (`:24-38`) | stale commands linger |
| Multi-tab | drives a background agent tab over CDP (`ax.py:758-759`, `browser.py:871-902`) | per-page sessions | target tab must be active (`service-worker.js:103-110`) | deliberate privacy trade |
| Privacy | none (external service) | none inspected | triple substring blocklist (`content.js:6-12`, `protocol.js:6-12`, `BrowserPrivacyPolicy.swift:6-21`) | over/under-blocking |

## Findings

**1. Identity and invalidation.** browser-use's ids are Chrome backend node ids: stable for the DOM node's
lifetime, printed once, reusable in `bu.*` and raw CDP (`ax.py:96-99,546`). A second look only *annotates*
the same ids with `*` (`:603`). Invalidation is implicit: `DOM.resolveNode` fails for a removed node, and
`POINT_JS` refuses detached, disabled, inert, hidden, off-viewport and file inputs (`:199-216`). Thozha
restarts ids at `d0` every observation (`content.js:88`; the test reuses `d0` deliberately,
`tests/content-runtime.test.js:120-150`), so the only cross-look contract is the `observationToken`
(`content.js:132-133`) plus a role/label recheck (`:137-139`). Safe but weak: the token never expires, so an
action can land minutes later, and duplicate labels are unactionable because `resolve` returns nil for
`exact.count > 1` (`Objective.swift:1051-1056`) — browser-use can still address the second “Submit” by id.

**2. Effect verification is dispatch-only in the adapter.** browser-use probes before and after every action:
document identity, URL, title, a DOM-mutation counter (style throttled per element per 200 ms; attribute
rewrites deduped), `input`/`change` counts, and same-origin frames (`ax.py:109-170`). `_change` prints
`navigated` / `page changed` / `no change` (`:790-801`), and `settle` waits for `readyState`, network quiet
and 80 ms mutation quiet, capped at 800/3000 ms (`:406-448`). Thozha computes `stateChanged` only from the
target's own value/checked/selected (`content.js:122-127,169`), forwards it (`service-worker.js:229-232`),
then Swift discards it and returns true on `dispatched` alone (`BrowserExtensionEnvironment.swift:173,201`).
The engine re-observes and infers effects from window title, status elements and control-count deltas
(`Objective.swift:641-660,1015-1050`), so a press that navigates with a new title verifies; an SPA route/text
update with a stable title and fewer than 3 control changes is “unverified” and triggers a replan — the
duplicate-action failure mode.

**3. Navigation races.** browser-use retries `_capture` up to 21 times on execution-context loss
(`ax.py:34-37,461-486`) and treats navigation as “wait for the new document”, not a failed action
(`:439-443`). Thozha re-injects on every observe (`service-worker.js:120`) but `classifyInjectionError`
wraps only `executeScript` (`:121-124`); the following `sendMessage` has no retry, so a click that navigates
can surface as generic `observe_failed` (`:128`). `content.js` has no load/quiet wait at all.

**4. Target validation and clicks.** browser-use refuses a covered target and names the occluder
(`ax.py:702-755`); `type` re-reads the field and never prints password values (`:846-859`). Thozha validates
role/label/sensitivity/disabled (`content.js:135-141`) but dispatches `el.click()` (`:147`) — a synthetic
click that bypasses hit-testing, focus, `pointerdown`/hover sequences and fires on covered elements. Hover
menus will not open; covered buttons are clicked silently.

**5. Keys are advertised but unsupported.** The planner is told `key` and `menu` exist in browser mode
(`Objective.swift:1167`), but `perform` returns false for both (`BrowserExtensionEnvironment.swift:181-186`);
`needsFreshObservation` even treats `key` as batch-safe (`Objective.swift:912-918`). Search boxes needing
Enter, or Escape to close an autocomplete, are unreachable. browser-use types the last character as a key
event and supports `enter=True` (`ax.py:840-851`).

**6. Frames, shadow DOM.** Neither `manifest.json` nor `executeScript` requests `allFrames`
(`service-worker.js:120`), and `candidates()` uses top-document `querySelectorAll` (`content.js:59`), so
iframe- and shadow-hosted controls (payment widgets, embedded editors) are invisible. Stagehand pierces open
and closed shadow roots (`selectors.ts:6-58`) and resolves frame chains with a readiness budget
(`frameChainResolver.ts:102-147`).

**7. Cancel, reconnect, tabs.** Cancel removes queued and in-flight commands (`BrowserCommandBroker.swift:100-116`),
but content actions are synchronous, so an in-flight click cannot be interrupted; `isCancelled` is checked
only between commands (`service-worker.js:181,226`). On disconnect, native `inFlight` is not purged and
`connected` is a 35 s poll heuristic (`BrowserCommandBroker.swift:59-75`); pending calls fail only via the
30 s timeout (`:24-38`). The extension backoff is sound (`service-worker.js:46-72,269-292`). Tabs: Thozha
requires the target tab to be active (`service-worker.js:103-110`); browser-use drives a background tab over
CDP (`ax.py:758-759`) — a capability Thozha deliberately trades away.

**8. Privacy.** Three hand-copied substring lists (`content.js:6-10`, `protocol.js:6-12`,
`BrowserPrivacyPolicy.swift:6-12`) will drift. `bank`, `health`, `patient`, `auth.`, `login.`, `.local`,
`localhost` block unrelated hosts and local development; `\bcard\b` (`content.js:52`) hides legitimate
“Gift card” controls. Detection is URL/title only, so an authenticated banking SPA on a neutral host is not
excluded. Per-field `sensitive()` exclusion is otherwise good.

## Prioritized recommendations

1. **Return real effect proof from `act` and require it natively.** In `content.js`, capture
   `{url,title,docToken,mutationSeq,inputEvents,readyState}` before dispatch and after a quiet settle;
   return `{dispatched, confirmed:"navigated|changed|no-change", url, title}`. In `service-worker.js`,
   retry the post-action observe once after `chrome.tabs.onUpdated` `complete` or 250 ms. In Swift, make
   `perform` return a typed result and accept only `changed|navigated` (`BrowserExtensionEnvironment.swift:173,201`).
2. **Add a bounded settle loop** (MutationObserver + rAF + `readyState`, 150–400 ms quiet, 3 s cap) before
   every observation; port browser-use `settle` (`ax.py:406-448`). This removes the half-built-page read.
3. **Expire observation tokens** and bind them to a probe fingerprint (URL + doc token + mutationSeq);
   reject with `stale_target` after a short TTL. Keeps SPA route changes invalidating cleanly.
4. **Add ordinal disambiguation to `resolve`**: when labels tie, accept `label [2]` or return all matches
   with role+index instead of nil (`Objective.swift:1051-1056`); add substring/nearby-text and placeholder
   matching. Never guess — refuse only when still ambiguous.
5. **Frame + shadow support**: `executeScript({target:{tabId,allFrames:true}})`, tag observations with
   `frameId`/frame URL, merge in frame order, refuse cross-origin frame actions; queue shadow roots as in
   `selectors.ts:6-58`.
6. **Real pointer dispatch**: hit-test via `elementFromPoint` and refuse when covered
   (`ax.py:199-216`); send `pointermove`/`pointerdown`/`pointerup`/`click`, focus the target, and emit hover
   for menu openers instead of `el.click()` (`content.js:147`).
7. **Implement `key`** (Enter/Escape/Tab/arrows) and `enter:true` on fill, and align the advertised action
   list with the executor (`Objective.swift:1167` vs `BrowserExtensionEnvironment.swift:181-186`).
8. **Consolidate the privacy policy** into one generated list shared by content/protocol/Swift; match
   hostname suffixes, not substrings; escalate to full-page exclusion when a visible password/card field
   exists; drop bare `\bcard\b`.
9. **Fail fast on disconnect** (`BrowserCommandBroker.swift:24-38,59-75`): purge `inFlight` with
   `disconnected` when the poll goes stale instead of waiting 30 s; on `stale_target`, re-observe and
   re-resolve once before counting a failure. Also clear tokens after `navigate`
   (`BrowserExtensionEnvironment.swift:151-159`) so the next act reports `stale_target`, not a content-script
   “Page changed” string.
