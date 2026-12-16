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
3. [ ] Tab drag between groups (done) and between windows (not done)
4. [ ] Supervisor checkpoint and safe resume (no repeat of consequential actions)
5. [ ] Voice tab switching across windows
6. [ ] Frame-pacing instrumentation (CADisplayLink / NSView.displayLink)
7. [ ] Headless fixture tests for browser_control
8. [ ] One final DMG

## Blocked (platform)
- Passkeys and Keychain autofill: need associated-domains entitlement, provisioning profile and a paid Apple Developer account. Fallback: system password AutoFill inside WKWebView where macOS provides it.
- WebKit: no Chrome extensions; DRM limited to what WebKit supports.
