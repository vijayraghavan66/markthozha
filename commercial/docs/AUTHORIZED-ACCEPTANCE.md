# Authorized Mac acceptance handoff

This runbook is for a personally owned or explicitly authorized isolated Mac. Do not use an existing corporate browser profile, company repository, client data, existing signed-in tabs, or real credential data. The MDM-managed development Mac is not authorized for active browser, desktop, voice, screenshot, or synthetic input acceptance.

## Source and build

Use the published `codex/commercial-integration` checkpoint listed in `CAPABILITY-OWNERSHIP.md`. From `commercial/app`:

```sh
swift test --scratch-path /tmp/thozha-authorized-tests --filter 'BrowserCommandBrokerTests|BrowserExtensionEnvironmentTests|NativeBridgeProtocolTests|BrowserPairingStateTests|CapabilityRouterTests'
swift build -c release --product ThozhaPreview
swift build -c release --product thozha-native-host
```

Build the unpacked extension source into a new archive (never overwrite an existing archive):

```sh
commercial/browser-extension/tools/package.sh /absolute/path/to/new/thozha-browser-companion.zip
```

Run the official Preview build-only pipeline before installation. It must remain build-only until the exact signing and installation target have been reviewed. Do not migrate credentials; enter disposable provider credentials in the isolated environment if provider acceptance is authorized.

## Chrome setup

1. Create a fresh Chrome profile using Chrome's supported profile UI on the authorized Mac. Do not reuse the normal profile.
2. Load `commercial/browser-extension` as an unpacked extension using Chrome's supported developer workflow.
3. Record the exact extension ID from Chrome and the verified absolute host executable path. Register it in the current user's Chrome host directory with `commercial/native-messaging/install_chrome_host.sh <extension-id> <absolute-host-path>`. The installer refuses invalid IDs, symlink executables and overwriting an existing manifest. For an offline installer test, pass an isolated third-argument directory; do not point that test at a browser profile.
4. Verify registration with Chrome's supported diagnostics. The installer writes only the current user's Chrome Native Messaging Hosts directory. Do not change enterprise policy or install into a managed profile.
5. Launch the isolated Preview application, open Settings → Browser companion, generate a one-time code, and pair from the extension popup. Pairing binds the native app to this extension installation's persistent client ID as well as Chrome's exact host allowlist. Confirm status and then unpair once to verify revocation.

## Browser acceptance

Use only a disposable local fixture page or public non-authenticated test pages. Confirm active-tab inspection, sanitized title/URL, bounded relevant text, disabled controls, sensitive-field omission, active-tab identity, click verification, HTTP(S) navigation, opening a new tab, page scroll, stale element rejection, task progress, pause/resume/cancellation, reconnect and malicious page text treated as untrusted. Grant the optional tab-list permission only from its explicit popup button, then grant any per-site host permission individually. Confirm tab switching never reaches a site lacking permission. Include a multi-step task that the shared ObjectiveEngine independently verifies. Record failed first attempts and reruns with the exact build and extension ID.

Opening a new tab works without the optional `tabs` permission. If neither `tabs` nor the opened site's optional host permission is granted, Chrome may omit the tab's URL/title from the returned object; verify creation and keep page-level completion unverified until authorized observation is available.

Do not test password, payment, authentication, account, corporate or client workflows. Do not submit consequential forms. Native operation handlers support a bounded subset; report unsupported browser tasks honestly.

## Cleanup and rollback

Close the isolated Preview application. Unpair in Settings, then run `commercial/native-messaging/uninstall_chrome_host.sh <extension-id> <absolute-host-path>` to remove only the exact manifest created by the installer; it refuses any manifest whose contents differ. Remove the test extension/profile through Chrome's supported UI. Delete only fixtures and artifacts created by this run after confirming their exact paths. Preserve the signed Preview and user data that existed before the session. Roll back by restoring the exact previous app bundle from the recorded backup; never replace Thozha Personal.

This procedure has not been run on the managed development Mac. Registration, pairing, real Chrome APIs, app-driven browser execution, Dia compatibility, real voice and signed-app acceptance remain unverified until an authorized run completes.
