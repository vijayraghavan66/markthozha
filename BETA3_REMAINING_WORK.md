# Beta 3 remaining work (baseline d536ad2)

Status key: DONE = source + build/tests. PENDING = not started. Nothing here is runtime-verified; runtime acceptance happens in the authorized VM.

## Voice
- [x] Unified `VoicePhase`, `VoiceOrb`, status line, island wing (153aad7)
- [x] `interrupted` phase driven by real barge-in (d536ad2)
- [ ] Real browser/native execution progress in the voice UI (PENDING)
- [ ] Main-window <-> floating-island transition (PENDING)
- [ ] Microphone-permission and provider error recovery beyond Retry (PENDING)
- [ ] Dedicated cinematic voice view (PENDING)

## Browser
- [ ] Advanced interactions and recovery (PENDING)
- [x] Tab insert/reorder animation (02daad8)
- [ ] Passkey/autofill: EXTERNALLY BLOCKED (Apple docs unreachable; no workaround)

## UI
- [ ] Cinematic onboarding (PENDING)
- [ ] App-wide design system, typography, spacing (PENDING)
- [ ] Loading/empty/error components wired into screens (partial)

## Integration / release
- [ ] AppModel handler tests: blocked until handler logic moves into ThozhaCore (partial: finishBrowserCall)
- [ ] Feature matrix (PENDING)
- [ ] Full regression suite (PENDING, run at end)
- [ ] Credential-file audit (PENDING, run at end)
- [ ] Final Desktop DMG (PENDING; current DMG is from 153aad7)

## Codex integration
- [x] Path-proof fix 9251bbe applied as source patch (absolute, ~, $HOME, quoted, Desktop/Documents/Downloads destinations; confinement via SharedCore; Rust validator; extension test counting). Swift 659 / Rust 28 / ext 38+4 / runtime 45 pass. Runtime-verified: only by Codex in VM, not here.

## Six-workstream scope (baseline 2e4e6ad) — all PENDING, none started
1. Universal computer control (Observe→Understand→Plan→Execute→Verify→Recover on the existing Rust core + Swift adapters): PENDING
2. Automatic error recovery (bounded, checkpointed, no replay of uncertain side effects; wire into BrowserToolLifecycle / Supervisor / objective runner): PENDING
3. Cinematic Gemini Live view (dedicated view, mic-permission + provider recovery, window<->island handoff): PENDING
4. Floating island redesign (12 coordinated states, single shared voice session): PENDING
5. App-wide design system (tokens, Home/Conversation/Memory/Settings/Search/Notifications): PENDING
6. Cinematic single-screen onboarding (resume, detection, no mandatory Ollama): PENDING
Blocked: passkeys/autofill (Apple docs unreachable). Runtime verification: pending VM (Codex).
Final DMG from 2e4e6ad is current; no newer build exists.
