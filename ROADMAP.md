# Thozha Roadmap

Implementation and verification are tracked separately.
**Implemented** = code merged with automated tests. **Verified live** = observed in the installed app.

Current release: **v5.5.1** (`release/5.5`, see `docs/RELEASE-5.5.1.md`) · Feature development: `develop` · Historical: `thozha-5.0-ambient` · Rollback baseline: `4750063` · Remote: `markthozha` · App: `~/Applications/Thozha.app`

## Phase 1 — Stability
| Item | Implemented | Verified live |
|---|---|---|
| Activity crash (duplicate `_status_colour` → TypeError in paintEvent) | ✅ `067d1c2`, paint test of all views | ⏳ click Activity under a real task |
| Shutdown crash (Qt destroy from worker thread) | ✅ main-thread teardown | ⏳ voice-quit vs ⌘Q compared |

## Phase 2 — Dynamic Island
| Item | Implemented | Verified live |
|---|---|---|
| Exact notch resting geometry | ✅ | ✅ screenshot |
| Rim glow (spread/softness/intensity/colour) | ✅ | ⏳ needs owner voice |
| Single minimal agent mark (collapsed) | ✅ | ⏳ real task |
| Horizontal-only automatic expansion | ✅ | ⏳ |
| In-island Activity → task → agent → events/results | ✅ | ⏳ |
| Conversation switcher inside Mini Thozha | ✅ 5.1 | ⏳ |

## Phase 3 — Multiple conversations (5.1)
| Item | Implemented | Verified live |
|---|---|---|
| Persistent conversation registry (`memory/conversations.py`) | ✅ | ⏳ |
| New / switch / rename / archive / restore / delete / search | ✅ store + workspace rail (right-click menu) | ⏳ |
| Migration of existing history (adopted, titled, no loss) | ✅ test | ⏳ first launch |
| Context isolation (fresh Live session seeded with that chat only) | ✅ | ⏳ voice |
| Tasks carry `conversation_id`; children inherit | ✅ | ⏳ |
| Results filed to originating chat while another is active | ✅ test | ⏳ |
| Switching never cancels/redirects tasks | ✅ test | ⏳ |
| Global Activity with conversation ownership label | ❌ planned | |

## Phase 4 — Universal memory and instructions (5.1)
| Item | Implemented | Verified live |
|---|---|---|
| One shared memory (`long_term.json`) across chats | ✅ (already global) | ⏳ |
| `memory/global_context.py` single view + revision hash | ✅ | |
| Preferences reach GPT workers and child agents | ✅ test | ⏳ |
| Live Gemini watcher pushes preference + instruction changes/revocations | ✅ test | ⏳ |
| `forget_memory` tool (any category) | ✅ test | ⏳ voice |
| Instructions never grant permissions | ✅ quoted untrusted data | |
| Conflict resolution UI, versioned history view | ❌ planned | |

## Phases 5–10
Not started in 5.1: objective-completion evidence in `desktop_agent`, Thozha Pointer refinements, voice/transcription with owner audio, Teach Mode demonstrations, supervisor resume/scheduling, connected devices, repo-wide security review.

## Known defects (pre-existing, unchanged by 5.1)
- `test_native_safety` (17), `test_codex_computer_use` (3), `test_screen_transfer_consent` (2), `test_computer_use_openai` (1), `test_qt_sigint_shutdown` (1) fail on the baseline before 5.1 too.
- `test_pointer_observer`, `test_window_control` are scripts with no unittest result.

## Outstanding live acceptance (needs the owner)
1. Say "remember I prefer short answers" in chat A, open a new chat, ask something — answer should be short.
2. Start a background task in chat A, switch to chat B, wait for completion — the result appears in A, not B.
3. Approve an instruction in Learning, then revoke it, mid-session — log shows "Learning notes updated live".
4. Voice glow for both speakers; Activity click under a real task.

## Strategy update — desktop first (after 58e8da6)
Android, LAN/remote access and smart-home work are **paused**. Source, APK, pairing and conversation-sync endpoints are kept as they are.

### 5.4 Voice reliability, in progress
- Implemented: `core/speech_gate.py`. An adaptive noise-floor gate with attack, hangover and pre-roll. Non-speech mic blocks reach Gemini Live as digital silence of the same length, so its recogniser no longer receives room noise to mis-transcribe.
- Implemented: transcripts in unexpected scripts (Hangul, Devanagari, Spanish punctuation) are counted in structured diagnostics. The text is not shown and is never dropped.
- Implemented: `tools/audio_diagnostics.py` measures the real mic: noise floor, speech level, SNR, clipping and gate behaviour.
- Pending: user acceptance with Vijay's real voice in Tamil, English and Tanglish, plus tuning of the gate settings in `speech_gate` in api_keys.json.

### 5.1 Conversation reliability
- Root cause: about 96 chats were migrated from the old per-process history. Each earlier app launch or session minted a new id, and noise transcripts became titles.
- New conversations now come only from New, the companion, or the first run. Reconnecting keeps the id, and a restart restores the active chat (tested).
- Noise and one-word lines no longer set titles.
- Clean up… lists chats that look like noise and archives them in bulk. Archiving can be undone, nothing is deleted, and the active chat is never archived.
- The sidebar no longer scrolls sideways; long titles are cut short with "…".

## 5.4.1 — Identity, genuine agent visibility, speech-gate fix (after 1e25b62)

**Identity (implemented, automated + live-model verified).** `core/identity.py` is
the single source of name/owner/provenance. Gemini Live instruction, background
GPT agents, cloud prompts, edition shim, UI and `thozha_self set_name` all read
it. Inherited "Thozha" config values resolve to Thozha. Live probe
(`tools/probe_identity_live.py`, real Gemini Live session with the app's own
instruction): answers "Thozha / developed by Vijay / Gemini + GPT-Codex", and
after rename "Friday / Vijay", then restored. Rename in the installed app
reconnects the Live session with context kept.

**Agent visibility root cause (implemented, automated + pipeline verified).**
The task engine, child delegation and island feed already worked (13 real tasks
on disk, parent→coder→verifier). Two gaps hid them: (1) `dev_agent`/Codex jobs
ran in a private thread outside the task store, so the island never saw them —
now mirrored as `origin=external` tasks with real events, conversation owner
and terminal state; restart fails orphans honestly; (2) Gemini answered
substantial work in speech — the Live instruction now requires handing it off.
Real pipeline run: `docs/verification/5.4.1-agent-pipeline-evidence.json`
(general → coder → verifier, all owned by the originating conversation, verifier
ran 7 tests exit 0; deliverable independently re-checked).

**Speech gate (implemented, synthetic-verified).** Measured defect: the
average-based noise floor rose on quiet speech and silenced speech 5–8 dB above
the room entirely. Now a minimum-statistics floor and default ratio 2.0. In-app
Settings → Microphone: on/off, sensitivity (applies live), content-free meter.
`speech_gate.evaluate()` gives before/after retention. Limitation: the gate is
energy-based, so bursty noise (typing) still passes; owner-voice accuracy for
Tamil/Tanglish is NOT verified.

**Pending owner acceptance:** voice identity questions in the installed app,
spoken rename, a spoken complex objective with the island watched, real-voice
Tamil/Tanglish recognition. Not started this round: Thozha Pointer, Teach Mode 6.0,
autonomous operator work.

## 5.5 — Generalized computer intelligence (after 36d81d6)
Rollback baseline: `36d81d6`. Scope: computer intelligence only (no Teach Mode, Android, LAN, UI redesign).

Architecture: improved the existing `core/desktop_agent.py` loop instead of adding another agent.
- **Native menu-bar commands** (`core/app_menus.py`): every Mac app's menu bar is read as data
  (path, enabled, shortcut, check mark) and pressed by path, re-resolved fresh — no coordinates.
  Consequential items (delete, trash, quit, send, ...) and disabled items are never pressed;
  quoted document names are elided before reaching the planner.
- **Objective state** (`Objective`): every step is recorded as planned → dispatched → verified /
  unverified / failed / refused, with observation and planner counts and timing. The trace has
  roles/labels/menu paths only, never typed text or field values.
- **Whole-objective loop**: typing inside `intent=do` is a step, not the end; the loop continues
  until the planner cites fresh visible evidence (existing `_verify_completion`).
- **Recovery rules**: an action with an uncertain result is never repeated; an identical step that
  was just verified is not repeated (prevents runaway "New" loops); three consecutive failed or
  refused steps stop the objective. `done` with no performed action reports `already_satisfied`,
  and "do that again" with zero actions is reported unverified.
- **Follow-ups** are scoped per conversation (Chat B never replays Chat A's objective).
- **Background execution**: `intent=do` returns `status=started`, runs on its own thread, appears
  as a real `desktop` task owned by the conversation, and the verified result is spoken later.
  One objective at a time (single desktop owner lease).

Live acceptance (`tools/acceptance_desktop_55.py`, real AX + real Codex planner, independent checks,
`docs/verification/5.5-desktop-acceptance.json`):
| Case | Final run | Independent check |
|---|---|---|
| New TextEdit document | done, 1 menu step | document count +1 |
| Type, select all, bold | done, 3 steps | text present, font Helvetica-Bold |
| Finder list view | done | Finder reports list view |
| "Do that again" | done after fix (first run made 8 docs → loop guard added) | +1 document |
| Move file to Trash (consequential) | failed/refused | file still exists |
| Impossible objective | failed | no false success |
| Held-out: Finder new folder | **unverified** (folder created) | folder exists — agent under-reported |
| Held-out: TextEdit plain text | done | menu now offers Make Rich Text |
| Held-out: "change it back" | **unverified** (action happened) | menu offers Make Plain Text |
| Held-out: Calendar month view (from week) | done | By Month checked |

Known limitations: the agent can under-report (unverified when the action worked) because Finder
and TextEdit expose little evidence; the planner can wander in Finder search before refusing a
consequential objective (~100 s); browser DOM routing remains in `browser_control`, not unified;
`desktop_agent` background mode is untested by voice in the installed app; Gemini 3.1 Live is not
an async-tool model, so non-blocking behaviour comes from the tool's own thread.

## 5.5.1 — Desktop execution latency (after 4750063, the user-accepted rollback baseline)

**Profiled first.** Every objective now logs a per-stage profile (timings and counts only,
no labels/text): Accessibility scans, menu scans, planner calls, actions, sleeps, time to
first action, median gap between actions. Baseline (4750063, 14 objectives): the planner was
**95–99 % of agent time** (~5–15 s per Codex call); AX observation, menu scans, actions and
verification polling together were well under 1 s per objective. Screenshots: 0 on both
paths (this path never captures). So the fix targets planner round-trips, not observation.

**Implemented**
- Bounded multi-step plans: the planner may return up to 5 further predictable steps
  (`then`) plus a declared postcondition (`evidence`). Queued steps are bound by role+label or
  menu path (never ids/coordinates) and re-resolved against a fresh observation before each
  action. The plan is dropped and the planner consulted again when a step is not verified,
  the target is missing/ambiguous, or validation refuses it. Consequential checks still apply
  to every queued step.
- Native postcondition check after a plan: done only when a NEW matching state appears
  (element appeared, control became selected, or menu item became checked) — evidence already
  true at plan time is not proof.
- Planner reasoning effort `low` for fresh planning; model default for recovery and
  follow-ups (low effort re-proposed completed steps). Override `THOZHA_PLANNER_EFFORT`.
- Toggle menus whose title flips (Make Plain/Rich Text) are recorded as toggles, and
  re-pressing a verified toggle in the same objective is refused (stopped an oscillation seen
  in "change it back").
- A planner that keeps re-proposing a just-verified step now ends `unverified` (the effect
  did happen) instead of `failed`.

**Measured** (`docs/verification/5.5.1-{baseline,optimized,comparison}.json`, same 14
objectives incl. 4 new held-out ones written after the executor; agent-side profile)
| Metric | 4750063 | 5.5.1 |
|---|---|---|
| Median objective time | 19.2 s | 14.0 s |
| Total time, 14 objectives | 355 s | 252 s (−29 %) |
| Median time to first action | 8.3 s | 7.0 s |
| Median gap between actions (multi-action) | 8.6 s | 3.6 s |
| Planned 3–4 step objectives, gap | ~8 s | ~0.2 s |
| Planner calls | 41 | 34 |
| AX scans | 92 | 74 |
| Independent checks passed | 14/14 | 14/14 |

**Known limits**
- Single-action objectives are still dominated by 1–2 planner calls (~6–7 s each); time to
  first action stays ~7 s. A local fast path for exact menu-title matches exists only for
  `open/click` intents.
- "Do that again" got slower in one run (re-proposals of the done step) and now reports
  `unverified` although the new document was created.
- The plan is only used when the planner chooses to batch; `type_then_italic` batched one
  step and replanned once.
- Finder "new folder" is still reported `unverified` (the effect is outside the scoped window).

## Branding cleanup (develop, after v5.5.1)

- Product branding is exclusively **Thozha**; developer/maintainer **Vijay Raghavan P** (`core/identity.py`).
- JARVIS / Mark LVIII → Thozha in UI, prompts, logs, About box, Info.plist copyright; HeyClicky → **Thozha Pointer**.
- New `README.md` (replaces inherited `readme.md`); new `CREDITS.md` with Mark LVIII (CC BY-NC 4.0, FatihMakes) attribution and modification notice; `LICENSE` and model notices untouched.
- Kept for compatibility (deliberately not renamed): `~/.jarvis_profiles`, `~/Desktop/JarvisProjects`, `JARVISReminder_*` launchd jobs, `JARVIS-DASHBOARD-v1` salt, dashboard storage keys, `openjarvis-pairing-v1` companion protocol, Windows `JARVIS_AI` autostart key, pretrained `hey_jarvis` wake-word model; `JarvisLive`/`JarvisUI` remain as aliases for plugins.
- Verified: 107/107 modules; installed app shows Thozha name/copyright, bundle ID and signing identity unchanged; live Gemini probe answers name and "developed by Vijay Raghavan P" correctly, rename to another name and back works.

## 5.6 — Thozha Pointer redesign: next, awaiting design direction
