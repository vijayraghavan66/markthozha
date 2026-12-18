# Real-time browser architecture — research findings and proposal

Status: **research only, awaiting approval.** No production code changed for this document.
Base commit: `d79f1e3` (`beta3/unified-ecosystem`). Date: 19 Dec 2026.

## Evidence levels

Every claim is tagged:

- **[SRC]**: verified by reading the cited source file this session.
- **[DOC]**: verified by reading the cited official document this session.
- **[PRIOR]**: from earlier research notes in `commercial/research/notes/*.md`, which cite exact files at pinned revisions.
- **[KNOWN]**: general platform knowledge, not re-fetched this session. Check it before relying on it.
- **[HYPOTHESIS]**: inferred, not proven. Needs a measurement.

## Sources inspected

| Source | Revision / date | License | How |
|---|---|---|---|
| OpenAI, "Meet Skydive" — https://openai.com/index/meet-skydive/ | 14 Dec 2026 | proprietary (closed product) | [DOC], full text read |
| Freefall — https://github.com/walidboulanouar/freefall | `67d3757` | MIT | [SRC] `README.md`, `src/freefall/live/{agent,gemini,resolve}.py`, `instant.py`, `brain/stream_guard.py` |
| Opensky — https://github.com/saadkamal/opensky | `4c1b65e` | MIT | [SRC] `README.md`, `docs/fast-voice.md` |
| Gemini Live docs — https://ai.google.dev/gemini-api/docs/live-guide, `/live-tools`, `/live-session` | fetched 19 Dec 2026 | Google docs | [DOC] |
| browser-use — https://github.com/browser-use/browser-use | `b9e1469` | MIT | [PRIOR] `research/notes/browser.md` |
| Stagehand — https://github.com/browserbase/stagehand | `51350c7` | MIT | [PRIOR] `research/notes/browser.md` |
| Pipecat Gemini Live — https://github.com/pipecat-ai/pipecat | `16c2a9a` | BSD-2 | [PRIOR] `research/notes/voice.md` |
| google-gemini/gemini-live-api-examples | `349692e` | **no license**: read only, don't copy | [PRIOR] |
| Playwright — https://github.com/microsoft/playwright | GitHub API, 19 Dec | Apache-2.0 | license [SRC]; architecture [KNOWN] |
| Chrome DevTools Protocol — https://chromedevtools.github.io/devtools-protocol/ | — | — | [KNOWN] |
| CEF — https://github.com/chromiumembedded/cef | GitHub API, 19 Dec | BSD-3 (API reports NOASSERTION; `LICENSE.txt` is BSD) | [KNOWN] |
| Thozha | `d79f1e3` | — | [SRC] `LiveSession.swift`, `AppModel.swift`, `BrowserActions.swift`, `BrowserContextStore.swift`, `BrowserVoice.swift` |

I didn't do the CDP, CEF, Playwright-WebKit and WKWebView sections with fresh source reads; they're marked [KNOWN]. I used no subagents, so that research wasn't duplicated.

---

## 1. Why competitors feel faster: the core difference

### What Skydive does (from OpenAI's post) [DOC]
- "Skydive instead sends a **live video feed of the entire desktop** so the model can see the screen continuously, **including while actions are running**."
- "Your voice goes **straight into the model as a stream of audio tokens**."
- It "will often **start working on the first step of a task while you're still describing** the full request."
- They "optimized our inference stack" and "rebuilt the software that connects the model to your computer." That's **server-side work we can't copy**.
- Measured: 17× faster response than earlier ChatGPT computer use, and OSWorld tasks took about 2 minutes instead of 11.
- User input always beats agent input. It pauses for review before sends and deletes.

### What the open-source clones do [SRC]
**Freefall** (`live/agent.py:1-12`, `README.md` "How it works" and "Latency"):
1. **One realtime model hears and sees.** Mic audio plus change-gated screen frames go to Gemini Live (`_frames`, `agent.py:383-423`).
   - Frames are sent only when pixels changed (`diff_box`).
   - About 1 fps while you talk or it acts; one frame every 3 s when idle (`frame_gap`, `:366-374`).
   - Bursts right after an action (`burst_s`).
2. **The model names the target; a local resolver finds it.**
   - `resolve.py:1-11`: first the accessibility tree (no model, a few ms), and a grounding model only as a fallback.
   - "The live model never sends raw coordinates it is unsure of."
3. **A small, fixed tool set**: `act / find / check / say / task / draw` (`agent.py:560-571`).
   - `act` takes **lines** of a tiny command language (`click`, `type`, `press #N`, `scroll`).
   - Each line passes the safety gate **as soon as it arrives**.
4. **Instant commands skip the model** (`instant.py:1-26`): "scroll down", next/previous tab, back, forward, reload, zoom, "again".
   - Measured 23 ms p50 / 27 ms p95 to the first action, with no model call (`README.md` "Latency").
5. **Duplicate and cancel discipline:**
   - Each call id runs once. Re-sent calls get the stored answer (`_answered`, `agent.py:450-466`).
   - Withdrawn calls are cancelled while running (`tool_cancel`, `:480-486`).
   - When the user starts talking, running tools are cancelled (`_barge_in`).
   - A spoken "stop" refuses later calls (`_spoken_stop`).
   - `StreamGuard` stops a streamed line from running twice.
6. **Measured model cost per action** (`README.md` "Latency"):
   - Typing into an element: about 1.2 s p50, which is mostly the model's time to first token.
   - Clicking a pixel: about 1.7 s p50, because it waits for a safety decision.

**Opensky** (`README.md` "How fast is it", `docs/fast-voice.md`):
- "Scroll down" in **266 ms** from the last voiced audio to changed pixels.
  - It uses local Whisper, transcribing during the end-of-sentence pause, with "zero screenshots, zero model calls".
- Gemini Live, from end of speech to the first action request: **1.31 s** median (Gemini 4 Live, AI Studio).
  - Its test also showed the model reacting to a screen that changed mid-utterance (8/8 runs).

### What Thozha does today [SRC]
| Stage | Thozha `d79f1e3` | Freefall / Opensky |
|---|---|---|
| Model | `models/gemini-3.1-flash-live-preview` (`LiveSession.swift:29`) | Gemini 4 Live / `gemini-live-1` |
| Visual input to Live | **None.** Text only. Screenshots go through a separate, approval-gated path (`BrowserEngine.swift:35,193`). | Change-gated JPEG frames, about 1 fps |
| Page context to Live | Text summaries sent as **`realtimeInput.text`** (`AppModel.swift:636-642`), held at least 800 ms to batch changes, plus WorkspaceLedger text | Frames plus the accessibility list each turn |
| Simple commands | **Always a Gemini round trip** (no instant path) | Local grammar, no model, about 23–266 ms |
| Tool shape | One large `browser_control` tool with many actions and long guidance | 6 small tools; `act` takes a batch of lines |
| Target resolution | The model must pick `#eNN` ids from the text list; the local entity matcher only runs for some references | The model names a target; a local resolver finds it (accessibility first, then grounding) |
| Async tools | No `behavior` and no `scheduling` field (`grep` finds none in `LiveSession.swift`) | Declared per tool |
| Interaction primitives | JS in an isolated world (`domCall`), then `NSEvent` sent directly to `WKWebView` (`BrowserActions.swift:29-86`) | OS-level events plus accessibility |
| Waits | 24 fixed `Task.sleep` calls in the browser path (for example 900 ms in `BrowserVoice.swift:309`, up to 32×250 ms at `:332`) | Settle on change; quiet-window caps |

---

## 2. Root causes of the gap (ranked)

1. **Thozha can't see its own browser.** [SRC]
   - Live gets only a text list of up to 25 controls (`BrowserContextStore.swift:590`). Colours, images, layout and product cards are invisible to the model.
   - That's why "the rose gold one" and "what am I looking at" depend on brittle text matching.
   - Every competitor gives the model pixels plus a structured list.
2. **Every action costs a model round trip, and often several.**
   - Simple commands go through Gemini [SRC]. Freefall shows that alone is about 1.2 s p50 [SRC].
   - A failure adds an extra "inspect", then a retry: the 5–25 s cycles in the 18 Dec logs ([SRC] `BROWSER_REALTIME_INVESTIGATION.md`).
3. **Context is pushed as user-turn text.** [HYPOTHESIS, needs measurement]
   - `realtimeInput.text` is the same channel the user's typed text uses. A background page update can therefore start a model turn, or be read as an instruction, while the user is talking.
   - That fits the unprompted replies and the "kolappam" turns.
   - The docs say `send_client_content` is the channel for "incremental content updates and establishing context" [DOC live-guide "Turn coverage" section].
4. **Large tool plus large prompt.** [SRC]
   - One `browser_control` with dozens of actions and long guidance costs input tokens on every turn and gives more ways to pick a wrong or invented action (the 18 Dec log shows the made-up `open_url`).
5. **Old model and missing async features.** [DOC]
   - The current docs describe `gemini-live-1` / `gemini-4-live`. On those, function calling is `NON_BLOCKING` by default, `scheduling` (`SILENT`/`WHEN_IDLE`/`INTERRUPT`) exists, and tunable VAD has `prefix_padding_ms` and `silence_duration_ms`.
   - Thozha sets only `startOfSpeechSensitivity`.
6. **Fixed sleeps instead of settle signals.** [SRC]
   - 24 sleep sites; browser-use's settle is readyState, then network quiet, then 80 ms with no DOM changes, capped at 800/3000 ms [PRIOR].
7. **Speech input.** [SRC logs, PRIOR]
   - Background music was transcribed. Echo cancellation doesn't remove sound from other apps.
   - Tamil–English mixing goes to Gemini's built-in transcription; there's no local speech recogniser.
   - I found no evidence that transcription was the main cause of the 18 Dec confusion; the tool failures were.

---

## 3. Answers to the eight questions

### 1. Continuous multimodal awareness
**Decision: send the browser tab's own pixels to Gemini Live as change-gated video, alongside a compact text list. Don't capture the desktop.**
- Source: `WKWebView.takeSnapshot` on the active, non-private, authorized tab. It's already used (`BrowserEngine.swift:35`).
  - It needs no Screen Recording permission, because it's our own view [KNOWN].
  - It can't capture other apps, which is the privacy boundary we want.
- Rate: change-gated as in Freefall (`agent.py:366-423`).
  - About 1 fps while the user speaks or an action runs, a burst after each action, one frame per 3 s when idle, and none when the page didn't change.
  - Live caps video at **1 FPS** [DOC].
  - Use `mediaResolution: MEDIA_RESOLUTION_LOW` [DOC], which Freefall also defaults to (`gemini.py`).
- Session limits: audio-plus-video sessions last **2 minutes without compression** [DOC]. We already send `contextWindowCompression.slidingWindow` (`LiveSession.swift:150`), which the docs say makes sessions unlimited. Keep it, plus resumption.
- Never send: private tabs, unauthorized tabs, or a frame while a password, payment or credential field is focused or visible.
  - Reuse `BrowserPrivacyPolicy` and the existing sensitive-field flags; black out the field rectangles before encoding.
- Text channel: keep the structured list but shrink it to visible controls with stable ids, and send it as context, not a user turn (see 2.3).
- Cost: Freefall's `live/base.py:32` notes about $0.015 per minute of 1 fps video for the duplex model [SRC]. That's paid on the user's existing Gemini key, with **no new service**.

### 2. Reduce speech-to-action latency
Ordered by expected gain:
1. **Local instant commands** (Freefall `instant.py`, Opensky): scroll, back, forward, reload, next/previous tab, close tab, pause/play, zoom, "again".
   - Match on Gemini's **input transcription** as it arrives, then run locally and tell the model with a `SILENT` result or context note.
   - Target under 100 ms from the final transcript. Expected time to see the result is about the transcription delay plus under 100 ms.
   - This uses a **small closed command list, not free-form regex understanding**. Anything that isn't an exact match goes to the model. This fits your "avoid regex NL routing" preference, because ambiguous language never matches.
2. **Upgrade the Live model** to a current `gemini-4-live` / `gemini-live-1`, with `NON_BLOCKING` tools and `scheduling` [DOC]. Gate this by model, as Pipecat does [PRIOR].
3. **Tune VAD:** `silenceDurationMs` about 300 (Freefall default `silence_ms=300`, `gemini.py`), `prefixPaddingMs`, and keep low start sensitivity [DOC].
4. **Replace fixed sleeps with event settle signals:** WebKit navigation delegate commit/finish, plus a page-side quiet window from MutationObserver (80 ms quiet, 800 ms cap). Reuse the observer we already inject.
5. **One round trip per intent:**
   - Let the model send a short batch of actions (`act` lines), each checked and run as soon as it arrives.
   - Results come back with the outcome attached (navigated / changed / no change), so the model doesn't need a separate "inspect".

### 3. Reliable interaction with complex websites
- Keep the current order: page-script semantic action, then native `NSEvent` to `WKWebView`, then a coordinate fallback. Add **visual grounding from the same frame** when no element matches.
- Make the resolver local (Freefall `resolve.py`): the model names a target ("rose gold kurta card", "search box"), and Thozha resolves it.
  - Order: accessibility/DOM list → `BrowserEntityMatcher` → one grounding call on the current frame.
  - Ambiguity returns a question, never a guess.
- **Stable element ids across observations**, as in browser-use's backend node ids [PRIOR]. Our `#eNN` ids are already stable per element fingerprint; keep it so.
- Effect evidence on every action: URL, title, a mutation counter, and the target's value or selection (browser-use probe [PRIOR]). Return "navigated / changed / no change" to the model.
- **Trusted events:** JS-sent events have `isTrusted=false` and some sites ignore them [KNOWN].
  - `NSEvent`s sent to `WKWebView.mouseDown/keyDown` go through WebKit's real input path and arrive as trusted events [KNOWN]. We already do this (`BrowserActions.swift:41-86`).
  - **Make this the default for clicks and keys on real sites**, keeping JS for reads, scroll-into-view and value checks.
  - **Unverified live:** first acceptance test on an eligible Mac.

### 4. Eliminate repetitive model round trips
- Instant commands (above).
- Batched `act` lines run as they stream in (Freefall `brain/loop.py` header, `stream_guard.py`).
- **Call-id deduplication** [SRC Freefall `_answered`]: Thozha has cancelled ids, but no stored-answer map for calls re-sent after resumption [PRIOR voice.md P4].
- Outcome attached to every tool result, so there's no follow-up inspect.
- Context pushed by observation rather than pulled with "inspect" calls: with video plus the list, the model already sees the result.

### 5. Natural, uninterrupted conversation
- Stop sending context as user-turn text; use `clientContent` with `turnComplete:false` (context only) or a `SILENT` tool response [DOC].
- `NON_BLOCKING` tools so the model keeps talking while a page loads [DOC live-tools].
- Barge-in cancels only one-shot actions. Background agents and delegated jobs keep running (Pipecat `cancel_on_interruption` [PRIOR]; Freefall `_barge_in` [SRC]).
- A spoken "stop" or "nil" refuses later calls until the user speaks again (Freefall `_spoken_stop`).
- Prompt rules (already partly in `d79f1e3`): no repeated apologies; silent retry once for recoverable errors; one-sentence blockers.

### 6. Keep WebKit or migrate?
**Decision: keep WKWebView. Don't migrate now.** Revisit only if live acceptance after the changes above still fails on target sites.

| Option | What it gives | Cost and risk |
|---|---|---|
| **WKWebView (keep)** | Already integrated (tabs, profiles, observer, privacy, Teach Once, Dream). Native `NSEvent` input reaches WebKit. `takeSnapshot` gives frames with no extra permission. Safari user agent and compatibility. Small binary. | No CDP. No public network log (we use resource timing). `isInspectable` exposes Web Inspector for humans, not a supported automation API [KNOWN]. Passkeys need Apple's browser entitlement [prior finding]. Cross-origin iframes are closed to page scripts. |
| **CEF (Chromium Embedded)** | Full CDP in-process (Input.dispatch*, Accessibility tree, Network, DOM.backendNodeId). browser-use-style grounding. Chrome compatibility. BSD license [KNOWN]. | About 200+ MB framework, Chromium security updates are our job, a multi-week port of every browser feature, its own sandbox and helper processes to sign, and more memory per tab. |
| **Playwright WebKit** | Mature automation API | Playwright ships **its own patched WebKit builds** for testing; it can't drive the system `WKWebView` in our app [KNOWN]. Not usable as the product engine. |
| **External Chrome over CDP** | Already partly exists (browser extension and native host) | It isn't "Thozha is the browser" and contradicts the product direction. Keep it as a companion only. |

The evidence for keeping WebKit:
- The 18 Dec failures came from our own code (rejected typing ids, the reopen-refusal rule) and from missing perception, not from WebKit [SRC logs].
- Freefall and Opensky get their speed with **OS-level events and screen pixels, not CDP**. We have the same primitives inside our own view.

### 7. Open-source components we can legally reuse
| Component | License | Use |
|---|---|---|
| Freefall | MIT (`commercial/licenses/freefall-LICENSE` already in repo) | **Port the designs** (frame gating and pacing, call-id deduplication, barge-in policy, instant grammar, StreamGuard) into Swift, with attribution in `THIRD_PARTY_COMPONENTS.md`. It's Python, so there's no direct code reuse. |
| Opensky | MIT | Design reference for instant commands and latency methods. Add a license file if any code is copied. |
| browser-use | MIT | Port the effect probe and settle algorithm (JS snippets can be adapted with attribution). |
| Stagehand | MIT | Shadow-piercing selectors and frame-chain logic (JS), adapted with attribution. |
| Pipecat | BSD-2 | Reconnect and scheduling patterns. |
| Playwright | Apache-2.0 | Test runner only (already used in the headless browser-runtime tests). |
| gemini-live-api-examples | **none** | Reading only. **Do not copy.** |
| Skydive | proprietary | Product description only. |

`provenance_check.py` must be updated for any adapted code.

### 8. Without additional paid services
- All of the above runs locally or on the user's existing Gemini key.
- Video frames add token cost per minute on that key. **The user should control this:** a setting with low resolution and change gating, and it's off on battery saver.
- No new SaaS, no paid grounding model. If visual grounding is needed, use one call on the existing Gemini key; it's optional.
- Local Whisper (Opensky's approach) is a **possible later step** for instant commands. It adds a model download (Whisper is MIT), so it's out of scope for the first phase.

---

## 4. Proposed architecture (for approval)

```
mic ─────────────► Gemini Live (current model, NON_BLOCKING tools, tuned VAD)
                     ▲  audio
tab frames ──────────┤  ≤1 fps, change-gated, LOW res, sensitive regions masked, private tabs never
compact element list ┘  clientContent (turnComplete=false), not realtimeInput.text
     │
input transcription ─► InstantCommands (closed list) ──► local action ──► SILENT note to model
     │ (no exact match)
tool calls: act(lines) / find(target) / check(question) / say / task
     │
CallLedger (id → answer, cancelled ids, spoken-stop gate)  ← dedupe across resume
     │
Resolver: DOM/AX list → BrowserEntityMatcher → frame grounding (one call) → ask
     │
Executor: native NSEvent first for click/keys; JS for read/scroll/value; settle on events (no fixed sleeps)
     │
Outcome probe: url/title/mutations/target value → {navigated|changed|no change} in the tool result
```

Existing parts kept as they are: tabs, `BrowserContextStore` (as the list source), `BrowserEntityMatcher`, privacy policy, authorization, Teach Once, Dream, background agents (they reuse Executor and Outcome probe).

## 5. Implementation plan (phased, each phase measurable)

| Phase | Work | Expected effect | Measure |
|---|---|---|---|
| **A. Instrument** | Use the per-step timing added in `d79f1e3`; add end-of-speech (VAD `activity end`), transcription-final, tool-call arrival and first-frame-change timestamps | Real stage-by-stage numbers | p50/p95 per stage from one live session |
| **B. Instant path** | Closed command list on the final input transcript; local run; SILENT result | Simple commands without the about 1.2 s model step | end of speech → page change |
| **C. Live config** | Model upgrade (feature-gated), `NON_BLOCKING`/`scheduling`, VAD `silenceDurationMs`/`prefixPaddingMs`, context through `clientContent` | Fewer stray turns, talk while acting | stray-turn count, tool-call latency |
| **D. Tab vision** | Change-gated `takeSnapshot` frames to Live, masking, settings switch | Understands colours, images, layout | wedding-kurta and "what am I looking at" scenarios |
| **E. Tool reshape** | `act/find/check` with a local resolver plus a call ledger; keep `browser_control` for advanced actions during migration | Fewer wrong or invented actions; one round trip per intent | round trips per task; wrong-target rate |
| **F. Executor** | Native events by default; settle signals replace sleeps; outcome probe | Real-site reliability, lower latency | live acceptance on Amazon, YouTube, Google, a form, an editor |

Order: A → B → C → D → E → F. A–C are small, low-risk changes; D–E are the main architectural work; F can partly overlap E.

## 6. Acceptance targets (targets, not results)
- Instant command: under 100 ms from final transcript to dispatch; ideally under 1 s from end of speech to visible change.
- Contextual command: first action ideally within 2 s of end of speech (Opensky measured 1.31 s for the Live round trip alone).
- Zero duplicate consequential actions, zero false success, zero extra tabs for single-target requests.

**Measured so far: none.** All numbers above belong to other projects, measured on their setups. Thozha numbers need phase A on an eligible (non-managed) Mac.

## 7. Open risks
- **Model naming:** the model names in Google's docs (`gemini-4-live`, `gemini-live-1`) must be checked against the user's key before switching. Keep the current model as a fallback.
- **Video cost** per minute on the user's key. The user must be able to turn it off.
- **Gemini Live input transcription** for Tamil–English mixing is not measured; we have no evidence either way.
- **Trusted events through `NSEvent` → `WKWebView`** are believed to work but aren't verified live on Amazon or YouTube.
- **Live acceptance** is blocked on this managed Mac; every phase needs an eligible device.

---

## 8. Addendum: Predictive Intelligence Engine (research, not implemented)

### 8.1 Freefall source inspected (MIT, `commercial/licenses/freefall-LICENSE`)
Clone of https://github.com/walidboulanouar/freefall at commit `67d375713405aab12cea4bc5eadab121d822af71`, read directly.

| Concern | File | What it actually does |
|---|---|---|
| Instant commands | `src/freefall/instant.py` (444 lines) | Exact-phrase regex grammar (scroll N / page, next/prev tab, zoom, back/forward/reload/find/new tab/undo, press, click-at-pointer, "again"/"a little more" within 15 s). **Any connective word** (`and, then, to, with, that, ...`) rejects the match and sends it to the model. Browser-only shortcuts run locally only when the target app is a known browser. Output is ordinary command lines that still pass the safety gate. English + Spanish only. |
| Partial / early transcription | `src/freefall/audio/early.py` | Not streaming partials: once the speaker pauses for `pause_ms`, transcribes what was said so far; if no further speech arrives, that transcript is used, saving one STT round trip after the hangover. Any louder sound discards it. Default on only for local STT, because a cloud STT may be billed twice. |
| End of speech | `src/freefall/audio/vad.py` | Energy VAD, adaptive noise floor, 500 ms hangover. Shorter hangovers were measured and rejected because they cut words. Steady-noise escape ends utterances over fans/hum. |
| Change-gated perception | `app/Sources/FreefallClient/FrameGate.swift` (58 lines) | 256×160 luma grid, threshold 6; returns the changed rect or nil. Baseline kept until a change, so small edits accumulate. Grid was enlarged from 32×20 after it missed typed characters. |
| Duplicate prevention | `app/Sources/FreefallCore/SeenCommands.swift`; `src/freefall/live/agent.py` `_answered` | Bounded set of executed command ids per session; Live tool calls re-delivered after reconnect get the stored answer, never re-run. |
| Cancellation | `src/freefall/live/agent.py` `cancel_tools`, `heard_stop`; `server/session.py` stop | Cancel every running tool *before* waiting for any (so the planner can't slip in another); barge-in cancels calls; spoken "stop" refuses further tool calls until the user speaks again. A denied action bumps a counter so queued calls behind it don't run. |
| Decision routing / safety | `src/freefall/decide/local.py` | Offline conservative decider: risky-verb regex (send, delete, pay, sign in, ...), back-out button list, mild list. Used when no remote decider or it times out. |
| Instrumentation | `src/freefall/telemetry.py`, `BENCHMARKS.md`, `scripts/bench_speed.py` | Local JSONL with session-clock `t`; clocks measured from end of speech: endpoint, feedback, pointer, action, answer, done; planner calls and frames-to-model per run. |

**Freefall's own measured numbers (their machine, simulated app, from `BENCHMARKS.md`):** with a 0 ms model, instant `scroll` action p50 4 ms after release; with a 1200 ms model stand-in, a model-planned `search` reaches first action at ~2.06 s p50 versus `scroll` at ~0.88 s (hands-free, incl. 500 ms hangover + 300 ms STT). That ~1.2 s gap per command is exactly what an instant path removes. These are **not** Thozha measurements.

Things Freefall does **not** have, despite the request assuming it: no speculative target preparation from streaming partials, no Tamil, no browser DOM world model (it works on whole-screen frames + AX element tables).

### 8.2 Thozha's current pipeline (for comparison)
Mic → Gemini Live (server VAD, `inputAudioTranscription`, `LiveSession.swift:142–146`) → model decides → one large `browser_control` tool call → Swift resolves target from a ≤25-element text list → JS action → fixed sleeps → result → model speaks. **Every** command, including "scroll down", costs a full Live turn; page context is injected as user turns; nothing happens before Gemini finishes its turn.

### 8.3 Proposed engine
Deterministic Swift in `ThozhaCore`; no local LLM.

1. **Transcript stream tap.** Gemini Live already streams `inputTranscription` fragments during speech. Feed them into a local `IntentPredictor`. No second STT needed; Gemini Live remains the conversation. Optional fallback: Apple `SFSpeechRecognizer` with `requiresOnDeviceRecognition` (Freefall's `OnDeviceSpeech.swift` pattern) for English; **Tamil on-device support must be checked per macOS version before relying on it** — not verified.
2. **Instant grammar (port of `instant.py` ideas, rewritten in Swift, attributed).** Closed vocabulary: scroll up/down/page/again, back, forward, reload, next/prev/close tab, switch to tab N, pause/play, mute, zoom, find, open result N / "open it" when one link is highlighted. Tamil + Tanglish lexicon (e.g. "கீழே போ / keezha po", "மேலே / mela", "பின்னாடி / pinnadi", "நிறுத்து / niruthu", "அடுத்த tab / adutha tab"), normalised Unicode + romanised forms. Freefall's connective-word rejection rule is kept and extended to Tamil connectives (e.g. "அப்புறம்/appuram", "அப்படியே", "ஆனா") so compound requests always go to Gemini. Note: this is a closed grammar, not general NL routing.
3. **Speculative preparation, no speculative side effects.** On a stable partial (unchanged for ~250 ms) the predictor may only: resolve the target in the world model, pre-compute geometry, highlight a ghost cursor, prefetch an element description. It never clicks, types or navigates until the final transcript (or Gemini's turn-complete) confirms the same intent. Any new partial that changes the intent cancels the preparation (generation counter, like Freefall's `denials`).
4. **Gemini suppression for handled turns.** When an instant command executes, send Gemini a short `clientContent` note ("[local] scrolled down") with `turnComplete: false` so it stays aware but doesn't plan. Risk: Gemini Live may still respond to the audio turn itself; mitigation options are (a) ignore/cancel its tool call for that turn via the existing withdrawn-call path, (b) instruct it that `[local]` notes mean "already done, reply briefly or not at all". **Needs live verification**; this is the biggest unknown.
5. **Incremental world model.** Reuse `BrowserContextStore` + MutationObserver deltas already in the page runtime: per tab, an element table (stable ids, role, name, nearby text, bbox, visibility), ordered result lists, last user click, media state, freshness timestamp. Local reference resolver (already have `BrowserEntityMatcher`, ordinal, "this/that") answers "the third one", "the black one", "open it" without Gemini when exactly one candidate matches; else escalate.
6. **Adaptive visual context.** FrameGate-style luma grid over the WKWebView snapshot (`takeSnapshot`, tab only, no Screen Recording needed); send a frame to Gemini Live only when changed **and** the turn needs vision (unresolved reference, image/colour question), ≤1 fps, ~768 px, secure/payment fields masked, private tabs never.
7. **Streaming execution.** Validated commands enter the existing executor queue (one foreground queue, per-tab serialisation). Each result carries `{navigated, changed, unchanged}` from a page signature, replacing fixed sleeps with mutation-quiet waits.
8. **Deterministic local verification.** URL/title/DOM-signature postconditions per action type (scroll → scrollY changed; back → history index changed; open result → URL matches href). No model call to verify.
9. **Budgets and quota.** Per-session context budget (element table capped, deltas only), session compression (summarise older turns locally into objective + constraints + last referents), one in-flight Gemini request per turn, call-id dedupe (`SeenCommands` port), exponential backoff with a retry cap of 1 for transient errors and 0 for side-effecting calls, background-agent token/minute caps and a global "agents paused when quota low" switch. Never circumvents provider quotas.
10. **Instrumentation first.** Monotonic clocks per turn: speech-start, first partial, end-of-speech (Gemini activity-end), final transcript, route decision (instant/local-resolve/model), dispatch, page change observed, verification, response audio start. Local JSONL like `telemetry.py`; p50/p95 reports.

### 8.4 Reuse and licensing decision
- **Port, with attribution in `THIRD_PARTY_COMPONENTS.md`:** FrameGate algorithm (58 lines), SeenCommands (31 lines), instant-grammar structure and connective-rejection rule, cancel-all-then-wait ordering, early-transcription idea, telemetry clock schema. All MIT; keep the copyright notice.
- **Don't reuse:** Freefall's Python brain/server (different runtime), its whole-screen capture (we only need the tab), its model routing (we stay Gemini-first).
- No new dependencies, no paid services.

### 8.5 Expected vs measured
| Command class | Today (expected, unmeasured) | With engine (expected) | Measured |
|---|---|---|---|
| "scroll down", back, next tab | Gemini turn + tool + sleep, est. 1.5–3 s | end-of-speech + local dispatch, est. <300 ms after Gemini's activity-end | none |
| "open the third result" | 1–2 Gemini turns | local resolve if unambiguous, <500 ms | none |
| "open the rose gold one" (text-visible) | 1–3 turns | local match; else 1 turn with one frame | none |
| Complex/multi-step | N turns | unchanged count, fewer retries | none |
| Gemini calls per simple command | ≥1 | 0 (plus one non-planning note) | none |

The ~1.2 s/turn saving is inferred from Freefall's benchmark, not from Thozha. Thozha's actual end-of-speech latency depends on Gemini Live's server VAD, which we can tune but not replace without losing natural conversation.

### 8.6 Risks specific to this design
- Gemini Live may answer or act on a turn we already handled (8.3 #4). Must be tested before rollout.
- Partial transcripts for Tamil/Tanglish may be unstable; speculation must tolerate rewrites (prepare-only, so harmless).
- Closed grammar must stay small; anything uncertain goes to Gemini. Mis-routing a compound request locally is worse than a slow turn.
- Ghost-cursor previews must not move the real pointer or steal focus.

### 8.7 Suggested order (pending approval)
Instrumentation → instant grammar + dedupe + `[local]` note (verify Gemini behaviour live) → local reference resolution → FrameGate-gated frames → speculative preparation → budgets/compression.

## 9. Implementation status (after 8b088b8)

Code: `ThozhaCore/RealtimeIntelligence.swift`, `ThozhaPreview/AppModel+Reflex.swift`, `AppModel+VisualFeed.swift`.
Tests: `RealtimeIntelligenceTests` (15). Automated only — **no live measurements yet**.

| Phase | Implemented | Not done / unverified |
|---|---|---|
| 1 Foundation | `LatencyTrace` (monotonic, p50/p95/max per stage pair, logged per reflex); `ExecutionArbiter` (tool-ID exactly-once, cross-source dedupe 4 s, spoken-stop latch until next speech) in front of `browser_control`; barge-in cancels all in-flight quick tool calls; page/ledger context sent as `clientContent` with `turnComplete:false` instead of `realtimeInput.text`; 120 ms pre-dispatch sleep reduced to 60 ms for navigating actions only | Remaining fixed sleeps in the page-action executor; stage marks for mic/VAD (Gemini owns VAD — not observable client-side) |
| 2 Reflex | Canonical actions; NFKC normalization; script-based language hint; connector rejection; extensible dictionaries; new `next_tab`, page-level `media`, `find`, `select_all` executors with read-back verification; local "already handled" note to Gemini; `.auto` language no longer restricts transcription hints; reply-in-user's-language rule | Dictionary entries for te/ml/kn/bn/mr are minimal; no accent/ASR-variant mining from real transcripts |
| 3 Predictive | `IntentPredictor` prepares from partial transcripts, discards on change, confirms once after ~350 ms stability; only side-effect-free actions run (close-tab stays with model) | Element pre-ranking for *model* actions ("the third one") while speaking is not wired; existing `resolveReference` is used at call time |
| 4 Awareness | Opt-in change-gated JPEG frames (vendored Freefall `FrameGate` + `VisualFrameBudget` 1/s, 20/min, ≤768 px, q 0.5), active authorized tab only; password/card/OTP inputs blacked out; frame suppressed if masking query fails; private/sensitive tabs never sent | Targeted high-res crops; unified DOM+visual world model beyond the existing `BrowserContextStore` |
| 5 Gemini | Background-context channel; `ProviderBudget` (per-consumer quota, in-flight dedupe, exponential backoff, ≤1 retry, never for consequential); session resumption + sliding-window compression were already on | Model name **not changed** — newer Live model names not verified against the user's key; NON_BLOCKING tool behaviour not enabled; `ProviderBudget` only gates visual frames so far |
| 6 Interaction | Read-back verification for new reflex executors | Native WebKit trusted-input path, RTL/IME input tests, remaining fixed sleeps |
| 7 Acceptance | Unit tests across 16 languages for the reflex table | **No live acceptance** (managed device) |

### Language capability matrix

| Language | Provider (Gemini Live) | Local reflex dictionary | Tested |
|---|---|---|---|
| English, Tamil (script + romanized), Hindi (script + romanized) | Listed by Google as supported (verify on key) | Yes (broad) | Unit only |
| Telugu, Malayalam, Kannada, Bengali, Marathi | Listed by Google | Minimal (scroll/back) | Unit only |
| Spanish, French, German, Arabic, Mandarin, Japanese, Korean | Listed by Google | Core set | Unit only |
| Any other provider language | Auto-detected by provider | None → Gemini fallback | Unverified |

No language is verified live.
