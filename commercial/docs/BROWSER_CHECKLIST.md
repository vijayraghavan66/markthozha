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
