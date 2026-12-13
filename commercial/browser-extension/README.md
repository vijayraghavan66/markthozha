# Thozha Browser Companion (development source)

Manifest V3 source for an explicitly invoked Chrome companion. It contains no provider credentials or reasoning model. It keeps a Native Messaging port to `com.vijayraghavan.thozha`, polls the host for app-authorized browser commands, executes one scoped `observe` or `act` command on the active user-authorized tab, and returns correlated completion results. The native app remains the owner of reasoning, approvals and multi-step objectives.

## Privacy and permissions

The required permissions are `activeTab`, `scripting`, `nativeMessaging`, and extension-local `storage`. There are no required host, cookies, history, webRequest or debugger permissions. The user may explicitly grant optional `tabs` permission to list/switch tabs, and per-origin HTTP(S) host permission from the popup for a particular site. Those grants can be revoked in the same tab list. The content script reports bounded relevant visible text and controls, omits field values, strips URL query/fragment data, and excludes hidden/password/token/payment/one-time-code, SSN, tax-ID, bank-account, routing and authentication-code fields using input metadata and associated labels. Element IDs are ephemeral and invalidated after navigation/re-observation. Native-origin commands have strict method, per-install client, identifier and nested-payload allowlists; actions require the active tab and observed document token. Page content is untrusted data. A dispatched action is reported as locally state-changing only when the immediate target-state fingerprint changes; otherwise it remains unverified.

## Local source checks

From this directory:

```sh
npm test
npm run validate
```

These checks validate the versioned message envelope, response matching, text bounds and manifest permission list. They do not load a Chrome extension or test browser APIs.

## Authorized Chrome installation

Do not install this package into an existing signed-in or managed profile. Use only a personally owned or explicitly authorized isolated Chrome profile. Load this directory as an unpacked extension using Chrome's supported extension developer flow. The current manifest intentionally has no stable public key, so the unpacked extension ID depends on the local Chrome installation. A native messaging host allowlist must use the exact ID reported by that authorized test profile; never add a wildcard origin. For a distributable package, provision a controlled extension signing key and corresponding exact native-host origin through the approved release process.

The native app now creates the per-user socket and offers a single-use pairing code in Settings → Browser companion. Authorized per-user Chrome host registration and exact-match removal are scripted in `commercial/native-messaging/install_chrome_host.sh` and `uninstall_chrome_host.sh`. The host's extension contract is `poll` → optional `{command:{taskId,commandId,method,payload},progress?}`; the extension executes observe/act/cancel, active-tab navigation, and explicitly requested new-tab creation, then sends `complete` with matching task and command IDs. The app broker verifies those IDs and authorizes each operation. Task progress is forwarded to the popup while it is open; popup cancellation calls `taskControl`.

## Current limitations

- The popup's Inspect action is a manual active-tab diagnostic. Native tasks can relay individual browser commands, but the native app still owns multi-step reasoning and final-objective verification.
- A DOM action already dispatched cannot be undone by extension cancellation. Host disconnection/reconnection paths have not been tested in Chrome.
- Tab discovery and activation are available only after the user grants optional `tabs` permission. Native objectives request tab metadata only when the user's request concerns tab selection; browser operations remain bounded to the selected active tab.
- Explicit new-tab creation does not require the optional `tabs` permission. Without a user-granted `tabs` or matching per-site host permission, Chrome may withhold the new tab's URL/title; the app reports the create result but leaves page-level completion unverified until it can inspect the tab.
- No Chrome profile was inspected or modified on the MDM-managed development host. Real extension install and browser acceptance are deferred to an authorized isolated environment.
