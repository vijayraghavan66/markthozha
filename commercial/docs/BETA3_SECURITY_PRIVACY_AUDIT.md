# Beta 3 security & privacy audit (source-level, 2026-12-18)

Scope: `commercial/` sources at the Beta 3 head, release build script, browser extension and native host.
Method: static review + pattern scans + existing automated tests. No live penetration test, no runtime traffic capture (managed Mac).

| # | Area | Finding | Status |
|---|---|---|---|
| 1 | Credentials in source | Scan for Gemini (`AIza…`), OpenAI (`sk-…`), GitHub (`ghp_…`) and PEM private keys: **0 hits** in `commercial/app/Sources`. | Pass |
| 2 | Credential storage | Provider keys in Keychain with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (`Keychain.swift`). UserDefaults holds only preferences (model name, pointer, excluded/granted app lists) — no secrets. | Pass |
| 3 | Transport | No `NSAllowsArbitraryLoads`, no custom `serverTrust` bypass. Provider calls go through `ProviderHTTP` with redaction of logged errors (`Redactor.redact`, 64 call sites). | Pass |
| 4 | Hardened runtime / entitlements | Signed with `--options runtime`; entitlements limited to `audio-input` and `automation.apple-events`. No JIT, no disable-library-validation, no sandbox exceptions. | Pass |
| 5 | Phone companion | Rust listener binds `0.0.0.0` (LAN reachable) while the user has started the companion. All RPC is ChaCha20-Poly1305 AEAD keyed by a QR pairing secret; invites expire (5 min); devices are revocable. Residual risk: LAN exposure of the port (DoS/fingerprinting only). | Accepted, documented |
| 6 | Browser extension | Native host restricted by `allowed_origins`; tab-scoped, app-authorized commands; extension never receives provider credentials (AGENTS.md rule, `BrowserAccessPolicy`). | Pass |
| 7 | Embedded browser | Private and agent tabs use non-persistent `WKWebsiteDataStore`; private tabs never shared with the assistant; per-host assistant allow-list; page text wrapped as `<untrusted_page>` with injection heuristics. `isInspectable` only enabled by an explicit user menu action. | Pass |
| 8 | Authentication | No password/passkey handling in-app. Sign-in is a user-initiated hand-off to the default browser. In-app passkeys need associated-domains + Developer ID. | Externally blocked (by design, no weakening) |
| 9 | Consequential actions | Central `ExecutionGate` approval; approvals are one-time; browser agents record consequential actions before dispatch so resume never repeats them (`BrowserAgentRecoveryTests`). New method fallback (`InteractionStrategy`) only runs when the failure proves non-delivery and re-checks policy for the alternative action (`InteractionStrategyTests`). | Pass |
| 10 | False success | OCR text cannot satisfy postconditions or be pressed via AX; `OutcomeVerifier` ignores OCR-only changes; island cards present `unverified` as needing attention, never success. | Pass |
| 11 | Child processes | `Process()` used for coding agent (sandboxed worktrees), git, pointer helper and acceptance tools; no shell interpolation of model text found in review of `CodingSandbox`/`CodingWorktree`. | Pass (review) |
| 12 | Privacy of perception | OCR/visual recovery disabled in file-selection dialogs (`allowsVisualRecovery`); OCR only on sparse AX trees; no screenshots persisted by the engine. | Pass |
| 13 | Release artifact | DMG content scanned for key patterns before publishing (see release notes). Local signing only — **not** Developer ID, **not** notarized. | Documented |

Not performed: dynamic analysis, fuzzing of the native-messaging protocol, dependency CVE audit with network access, live MDM-authorized acceptance.
