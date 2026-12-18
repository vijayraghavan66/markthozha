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

## Browser God Mode — round 2 (Teach Once 2.0, multimedia, Dream Mode, proactive, auth)
Automated evidence only. Live acceptance NOT TESTED (managed device; no browser/desktop automation here).
- [x] Teach Once 2.0: multi-tab/multi-site (typed navigation or a new tab = `open` step, click-caused navigation = step postcondition), search-URL inputs (`?q={query}`; only the search key kept, value never stored, other params dropped), optional steps for cookie/popup controls (skipped when absent), per-step expected host check, re-grounding retry once for stale/hidden/occluded (never for submit/unverified), waits while the user is actively interacting (takeover), step edit/remove/optional in Library and `edit_workflow` by voice (edits require re-approval). Old workflow JSON still decodes.
- [x] Multimedia: `pdf` (local PDFKit text with [page N]; cookieless fetch, so signed-in PDFs report unavailable), `images` (alt/caption/figures + tables; points to approved `look` only for undescribed graphics), `translate` (one bounded provider request, local swap, `kind=reset` restores). Timestamped video navigation from round 1.
- [x] Dream Mode: `dream` / `dream_jobs` / `cancel_dream` + Library → Dream. Persistent jobs (≤20), runs only while the app is open, gated on low power/thermal state and agent headroom, never double-claims, exponential backoff, disabled after 3 failures, "done" only when a report file was written and read back byte-for-byte.
- [x] Proactive: local, model-free signals (failed downloads, script errors, unfinished tasks, related tabs, repeated sites, transcripts); Off / Only important (default) / Helpful; 30-min cooldown per item, dismissal is permanent, never during a dialog, never auto-acts. Chip above the voice button; `suggestions` voice action.
- [x] Authentication: OAuth sign-in popups now return a real opener-linked WKWebView window, so Google/Microsoft/GitHub-style popups can finish in the original tab; Safari-equivalent user agent. Persistent sessions already use the default data store.
- [x] Performance: tab summaries use a total character budget, halved on low power or thermal pressure; Dream timer has a tolerance so wakeups are coalesced; proactive evaluation is at most once per 20 s with no model calls.
- Tests: BrowserAutonomyTests (6) + updated Teach Once test. Full regression: Swift 839/839, Rust 28, extension 38+4, page runtime 45, harness self-test.

### Authentication findings (verified against Apple's documented requirements, not tested live)
- Passkeys/WebAuthn in WKWebView for arbitrary sites require a browser entitlement (`com.apple.developer.web-browser.public-key-credential`), which Apple grants on request and which needs a paid Developer Program team. Associated Domains only covers the developer's own domains, so it does not enable passkeys for general browsing. Without the entitlement WebKit refuses WebAuthn calls from third-party origins.
- iCloud Keychain password AutoFill in a third-party WKWebView browser is not available. A full alternative is a Credential Provider extension or our own Keychain-backed password manager, which is not implemented and needs a security review first.
- Alternative today: "Open in Safari / default browser" for sites that need passkeys.

### Remaining (honest)
- Live acceptance of every round-1 and round-2 feature on an eligible, unmanaged Mac: NOT TESTED.
- Recording and replaying drag-and-drop and rich-text editing in Teach Once; conditional branches beyond optional steps; workflows across several windows.
- Autonomy against real complex sites (frames, shadow DOM, canvas editors) has not been verified beyond fixtures.
- Image/chart understanding beyond alt text needs an approved screenshot (`look`); no local vision model.
- Intelligent download processing (auto-inspect or organize) is not done; only failed-download suggestions exist.
- No measured performance numbers yet (no profiling run on an eligible machine).
- Passkeys and Keychain AutoFill: blocked as described above.

## Reliability pass (feature freeze) — automated evidence only
- DONE: custom ARIA combobox/listbox (select_option opens, picks exact-then-unique option, skips disabled, closes on miss); ARIA slider/spinbutton via bounded keyboard with readback, no overshoot; ARIA switch/radio/option observed.
- DONE: model-driven rich-text editors (execCommand cancelled → single beforeinput fallback, never both).
- DONE: CSS show/hide (style/class) now refreshes visibility and describes newly revealed controls (modals, menus, lazy content).
- DONE: occluded targets name the covering overlay (`covered_by_untrusted`) with a dismiss recovery hint.
- DONE: human takeover in the shared `browserInteract` path (voice, text, Teach Once, Dream all route through it): yields `paused_for_user`; the assistant's own native events are excluded.
- DONE: background agents use a content-free before/after page signature; dispatch alone is never "verified"; agents support drag/fill/rich_text/slider and never upload.
- Fixtures: `Tests/BrowserRuntime/complex.test.js` (nested shadow DOM, doubly nested frames, SPA route staleness, lazy load, modal overlay, custom controls) in the regression suite.
- OPEN: closed shadow roots and cross-origin frames are unreachable by design (visual fallback with approval only). Canvas apps rely on the approved `look` path; no new canvas grounding. Native WebKit event paths and all live sites: NOT TESTED (managed Mac). Suite summary label for the complex test reuses the "checks ok" counter text.

## Shopping reference bug fix ("open the rose gold one")
- [x] Descriptive references (colour/spec/price) are matched against whole result cards; compound colours match as exact phrases.
- [x] Ambiguous → one clarification; no match → say so (never open a different item).
- [x] Tab discipline in `open_link`: current tab unless new_tab; reuse an existing tab already on that URL; duplicate navigations within 4 s dropped.
- [x] Withdrawn Gemini Live tool calls no longer run.
- [x] Destination is checked against the requested descriptor (`destination_check`, `mismatch`).
- [ ] Live acceptance on a real shopping site (managed-device blocker).
- [ ] Variant pickers *inside* a product page (choosing the rose-gold swatch) are not covered by the matcher yet.
