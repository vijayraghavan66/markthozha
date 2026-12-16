# Thozha Browser — provider data audit and platform limits (source-level, unverified at runtime)

## Data sent to AI providers
| Path | Data | Gate |
|---|---|---|
| `BrowserAI.ask` | Page text (≤12k chars), selection, URL, title; multi-tab ≤5k each | Per-site permission (`aiAllowed`); private tabs refused; `Redactor.redact`; fenced `<untrusted_page>` |
| `BrowserAI.runLoop` | Page text (≤3.5k), element labels, URL | Agent tab is non-persistent (no user cookies); redaction; consequential-click approval via `BrowserVoice.isConsequential` |
| `browser_page` / `browser_control` (Gemini Live) | Title, URL, selection, page text, element list | Same per-site permission, redaction, untrusted marker; sensitive fields refused |
| Cookies, tokens, passwords, form values in password/card/OTP fields | Never read or sent | Snapshot omits values; `type` refuses sensitive fields |
| Screenshots | Tab previews are local `NSImage` only; never transmitted | Not taken for private/agent tabs |
| Offline mode | No provider call; non-local navigation refused | `Beta2Runtime.reasoning`, egress guard |

Favicons are fetched with an ephemeral URLSession (no cookies) from the visited site origin only.

## Supervisor integration
Background browser research now runs via `AgentSupervisor.spawn` (role `browser`): persisted record, resource-aware concurrency, cancellation. Its approvals still use `AppModel.askApproval`.

## Platform limits (WebKit / Apple)
- **Passkeys and iCloud Keychain autofill in WKWebView** require the `com.apple.developer.web-browser.public-key-credential` / associated-domains entitlements and Apple Developer provisioning. Not available without a paid developer account; **not implemented**. Safari-style autofill is therefore absent.
- No Chrome/WebExtension store extensions; DRM limited to what WebKit provides; some sites sniff for non-Safari agents.
- 120 Hz: WebKit and SwiftUI follow display refresh; no ProMotion-specific code and **no frame-pacing measurement was taken**.
- Not run: fixture tests, app launch, video/fullscreen checks (managed-device policy).
