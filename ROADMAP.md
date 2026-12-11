# Thozha Roadmap

Implementation and verification are tracked separately.
**Implemented** = code merged with automated tests. **Verified live** = observed in the installed app.

Branch: `thozha-5.0-ambient` · Remote: `markthozha` · App: `~/Applications/Thozha.app`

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
Not started in 5.1: objective-completion evidence in `desktop_agent`, HeyClicky refinements, voice/transcription with owner audio, Teach Mode demonstrations, supervisor resume/scheduling, connected devices, repo-wide security review.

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
