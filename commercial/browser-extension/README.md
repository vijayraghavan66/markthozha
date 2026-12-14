# Thozha Browser Companion (development source)

Manifest V3 source for an explicitly invoked Chromium browser companion, acceptance-tested in Chrome and Dia. It contains no provider credentials or reasoning model. It keeps a Native Messaging port to `com.vijayraghavan.thozha`, polls the host for app-authorized browser commands, executes one scoped `observe` or `act` command on the active user-authorized tab, and returns correlated completion results. The native app remains the owner of reasoning, approvals and multi-step objectives.

## Privacy and permissions

The required permissions are `activeTab`, `scripting`, `nativeMessaging`, and extension-local `storage`. There are no required host, cookies, history, webRequest or debugger permissions. The user may explicitly grant optional `tabs` permission to list/switch tabs, and per-origin HTTP(S) host permission from the popup for a particular site. Those grants can be revoked in the same tab list. A task that names or selects another tab first receives a narrowed metadata-only list; it does not inspect the previously active page before switching. Active-tab metadata is included only for an explicit current-tab or all-tabs request. User exclusions and sensitive-site filtering apply before tab metadata crosses to the native host. The content script reports bounded relevant visible text and controls, omits field values, strips URL query/fragment data, and excludes hidden/password/token/payment/one-time-code, SSN, tax-ID, bank-account, routing and authentication-code fields using input metadata and associated labels. Element IDs are ephemeral and invalidated after navigation/re-observation. Native-origin commands have strict method, per-install client, identifier and nested-payload allowlists; page actions require the active tab and observed document token. Page content is untrusted data. A dispatched action is reported as locally state-changing only when the immediate target-state fingerprint changes; otherwise it remains unverified.

The popup's **Allow current site** button requests only the active HTTP(S) origin using `activeTab`; it does not request tab-list access. New-tab creation can run without inspecting or enumerating the previously active page.

## Local source checks

From this directory:

```sh
npm test
npm run validate
```

These checks validate the versioned message envelope, response matching, text bounds, mocked Chromium API calls, loopback fixture state API and manifest permissions. They do not load a browser extension into Dia or establish live browser compatibility. The disposable acceptance fixture and coordinated live test sequence are in [ACCEPTANCE.md](ACCEPTANCE.md).

## Authorized browser setup

Use a personally owned or explicitly authorized isolated browser profile. For organization-managed devices, verify authorization for the specific device/profile and do not modify or bypass its policy. Load this directory using the browser's supported unpacked-extension workflow. The current manifest intentionally has no stable public key, so the unpacked extension ID depends on the extension path/browser. A native messaging host allowlist must use the exact ID reported by the authorized profile; never add a wildcard origin. For a distributable package, provision a controlled extension signing key and corresponding exact native-host origin through the approved release process.

The native app creates the per-user socket and offers a single-use pairing code in Settings → Browser companion. Chrome host registration uses `install_chrome_host.sh`; Dia uses `install_dia_host.sh` and requires its verified host directory as an explicit argument. Exact-match removals are provided by the corresponding uninstall scripts. No Firefox registrar or Safari Web Extension app target is included, so this source package does not claim Firefox/Safari compatibility. The host's extension contract is `poll` → optional `{command:{taskId,commandId,method,payload},progress?}`; the extension executes observe/act/cancel, active-tab navigation, and explicitly requested new-tab creation, then sends `complete` with matching task and command IDs. The app broker verifies those IDs and authorizes each operation. Task progress is forwarded to the popup while it is open; popup cancellation calls `taskControl`.

## Current limitations

- The popup's Inspect action is a manual active-tab diagnostic. Native tasks can relay individual browser commands, but the native app still owns multi-step reasoning and final-objective verification.
- The popup's **Allow current site** action requests optional host access for only the active HTTP(S) origin. It uses the action popup's `activeTab` grant and does not require the broader optional `tabs` permission.
- A DOM action already dispatched cannot be undone by extension cancellation. Dia Native Messaging registration, pairing, a host reconnect and a disposable fixture action are verified; no live app-originated task/cancellation was available without a configured reasoning provider.
- Tab discovery and activation are available only after the user grants optional `tabs` permission. Native objectives request tab metadata only when the user's request concerns tab selection; browser operations remain bounded to the selected active tab.
- Explicit new-tab creation does not require the optional `tabs` permission. Without a user-granted `tabs` or matching per-site host permission, Chrome may withhold the new tab's URL/title; the app reports the create result but leaves page-level completion unverified until it can inspect the tab.
- No provider key or microphone was used during Dia browser acceptance. The app-driven objective/cancellation gate still needs an authorized isolated provider configuration and a live browser task.
