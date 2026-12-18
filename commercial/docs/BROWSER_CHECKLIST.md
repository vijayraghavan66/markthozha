# Browser completion checklist (resume from here)

Branch `beta3/unified-ecosystem`. Status is source-level only; nothing is runtime-verified.

## Done
- [x] Vertical tabs, groups (persisted), split view with draggable divider, pinned tabs, favicons, hover previews
- [x] History (searchable), bookmarks, suggestions, find, zoom, private tabs, agent tabs
- [x] Download manager (progress, cancel, resume)
- [x] Voice `browser_control` tool, contextual links, verification, cancel
- [x] Supervisor-backed research, synced secondary-window profile, popup windows
- [x] Animated sidebar toggle (ef8b349)
- [x] Swipe-back and pinch-zoom (WKWebView flags, BrowserEngine.swift:67-68)
- [x] Provider-data audit: BROWSER_DATA_AUDIT.md

## Remaining (in order)
1. [x] Library sheet (Bookmarks / History / Downloads tabs, search, remove) — compiled, not run
2. [x] Permission prompt (inline allow button), private-mode look, browser settings tab in Library (search engine, AI sites, clear data) — compiled, not run
3. [x] Tab drag between groups and between windows (live WKWebView moved, no reload); "Move to new window" — compiled, not run
4. [x] Agent checkpoint (agent-checkpoint.json): resume after restart from last URL; consequential clicks recorded before execution and never repeated; Resume/Discard UI — compiled, not run. Resume re-plans from the page; it does not replay steps.
5. [x] Voice `windows` action and `select_tab` with `window` — compiled, not run
6. [x] Frame-pacing monitor (FramePacing.swift; enable with THOZHA_FRAME_PACING=1, logs p50/p99/on-time every 5s). Not measured.
7. [~] Unit tests for consequential-action detection, injection flag, checkpoint, step parsing (BrowserLogicTests, 4 pass). No WebView/GUI fixture tests (not run; GUI needs device authorization).
8. [x] Final DMG built
9. [x] Sidebar: width animates to 0 in Focus mode (webviews stay live)

## Blocked (platform)
- Passkeys and Keychain autofill: need associated-domains entitlement, provisioning profile and a paid Apple Developer account. Fallback: system password AutoFill inside WKWebView where macOS provides it.
- WebKit: no Chrome extensions; DRM limited to what WebKit supports.

## AI Browser God Mode increment (source-level; compiled + unit-tested, NOT live-run)
All reachable from the production `browser_control` tool (Gemini Live voice + text) and Library UI.
- [x] Awareness: trusted user gestures (click/change/submit/⌘-shortcut; never values, never synthetic) feed context → "what did I just click" (`last_click`), last_referenced for "this". JS errors / unhandled rejections captured per tab (private tabs excluded).
- [x] `summarize_tabs` (suspended tabs marked stale), `recall`/`restore`/`save_workspace` (Time Machine over local history + workspaces + unfinished agent tasks), history retention setting (7/30/90/forever) in Library → Settings.
- [x] Multimedia: `transcript` reads accessible caption tracks / visible YouTube transcript panel; timestamped summary; `op=seek query=X` jumps to the topic. Reports unavailable instead of inventing.
- [x] Developer: `console` (JS errors + failed requests, query strings stripped, redacted), `viewport` CSS-width testing, `tables` extraction.
- [x] Page transforms: `transform` reading/focus/dark/highlight/reset — local CSS in isolated world, reset restores.
- [x] Browser Teach Once: `teach_start`/`teach_stop`, Library → Workflows (record, review steps, approve/revoke, inputs, run, delete). Semantic steps (label+role+host), password/payment/sensitive pages excluded, 15 min/40 step cap, drafts need approval, replay re-grounds by label (refuses ambiguity), consequential steps still ask, final-site check.
- [x] Agent swarm control by voice: `agents`, `pause_agent`/`resume_agent`/`cancel_agent`.
- Tests: BrowserIntelligenceTests (9). Full regression: Swift 833/833, Rust 28, extension 38+4, page runtime 45, harness self-test.

### Remaining (next session, in order)
1. Live acceptance on an authorized device (this Mac is managed → GUI/browser automation not run).
2. Multi-tab Teach Once across sites with per-step tab ownership; parameterized `open` URLs.
3. Network request inspection beyond Resource Timing (WKWebView has no public network-log API; consider Web Inspector `isInspectable` for manual use).
4. Translation transform (needs a provider call over page text; route via ProviderBoundary).
5. Dream Mode / scheduled browser workflows (P2), proactive suggestions.
6. Passkeys/Keychain autofill still blocked (see Blocked). OAuth popups already handled via popup windows.
7. DMG: rebuild only after live acceptance.
