# Thozha Browser Companion (development source)

Manifest V3 source for an explicitly invoked Chrome companion. The extension does not contain provider credentials or a reasoning model. It talks to the native host `com.vijayraghavan.thozha` using version 1 JSON messages. The current popup can request native status/pairing and inspect or click controls in the active tab after the user opens the popup and chooses Inspect. The application-side task relay is still an integration dependency; this folder alone is not a complete native-to-browser objective loop.

## Privacy and permissions

The manifest requests only `activeTab`, `scripting`, and `nativeMessaging`; it has no host permissions, cookies, history, webRequest or debugger permission. `activeTab` is used for the tab in the user-invoked popup. The content script reports bounded visible text and visible interactive controls, omits field values, omits URL query and fragment data, and excludes password, token, payment and one-time-code fields. Element IDs are ephemeral and invalidated at each observation. Page content is untrusted data. A dispatched click is reported as verified only when the immediate target-state fingerprint changes; otherwise the UI labels it dispatched and unverified.

## Local source checks

From this directory:

```sh
npm test
npm run validate
```

These checks validate the versioned message envelope, response matching, text bounds and manifest permission list. They do not load a Chrome extension or test browser APIs.

## Authorized Chrome installation

Do not install this package into an existing signed-in or managed profile. Use only a personally owned or explicitly authorized isolated Chrome profile. Load this directory as an unpacked extension using Chrome's supported extension developer flow. The current manifest intentionally has no stable public key, so the unpacked extension ID depends on the local Chrome installation. A native messaging host allowlist must use the exact ID reported by that authorized test profile; never add a wildcard origin. For a distributable package, provision a controlled extension signing key and corresponding exact native-host origin through the approved release process.

Native messaging host registration and pairing are not provided by this source tree yet. The host currently expects the request methods `hello`, `status`, `pair`, `unpair`, `listTabs`, `activateTab`, `observe`, `act`, and `cancel`, with `{version:1,id,method,payload}` requests and matching `{version:1,id,ok,result|error}` responses. Pairing requires a short-lived code from the native application. The host/app must authenticate the pairing, enforce the paired extension ID, authorize objectives, and relay task/progress/cancellation messages before this can be used as Thozha's browser execution interface.

## Current limitations

- The popup's Inspect action is a manual active-tab diagnostic, not integration with native objective orchestration.
- Multi-step tasks, progress, pause/cancel, active-tab listing, independent final-objective verification and reconnection acceptance are pending.
- No Chrome profile was inspected or modified on the MDM-managed development host. Real extension install and browser acceptance are deferred to an authorized isolated environment.
