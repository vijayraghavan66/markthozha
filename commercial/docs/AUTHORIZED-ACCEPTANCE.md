# Authorized Mac acceptance handoff

This runbook is for a personally owned or explicitly authorized isolated Mac. Do not use an existing corporate browser profile, company repository, client data, existing signed-in tabs, or real credential data. The MDM-managed development Mac is not authorized for active browser, desktop, voice, screenshot, or synthetic input acceptance.

## Source and build

Use the published `codex/commercial-integration` checkpoint listed in `CAPABILITY-OWNERSHIP.md`. Before any app/browser operation, run the complete software gates from the repository root:

```sh
swift test --scratch-path /tmp/thozha-authorized-tests
python3 commercial/tools/provenance_check.py --no-write
npm --prefix commercial/browser-extension test
npm --prefix commercial/browser-extension run validate
swift build --package-path commercial/app -c release --product ThozhaPreview
swift build --package-path commercial/app -c release --product thozha-native-host
THOZHA_NATIVE_HOST="$PWD/commercial/app/.build/arm64-apple-macosx/release/thozha-native-host" \
  python3 -m unittest discover -s commercial/native-messaging/tests -p 'test_*.py'
commercial/tools/build_preview.sh --build-only
```

The build-only script requires a sandbox `sandbox.pub` and a local signing identity. If this isolated Mac has no sandbox key, build `thozha-license`, create a private temporary key directory, run `thozha-license keygen <key-dir>`, and pass that directory with `THOZHA_LICENSE_KEYS=<key-dir>` to `build_preview.sh --build-only`. Keep the generated private key outside the repository and out of the handoff bundle. Use disposable provider credentials only through the app's Settings/Keychain flow; never paste credentials into command history or the extension.

The final build remains isolated. Run `commercial/tools/audit_preview_bundle.py <exact-built-app-path>` and record its hashes, signature authority and warnings before any authorized installation.

For an authorized parity session, use the `ThozhaAcceptance parity55` mode and the same provider/configuration on both apps. `THOZHA_P55_ONLY` can select case names from the runner; do not launch this mode against a managed or existing signed-in profile.

The acceptance host needs a supported Apple Silicon macOS 14+ system with Xcode/Swift, Node/npm, Python 3, zip, `shasum` and `codesign`. The build output is a local-signed Preview candidate only; the local signer is not Developer ID and is not notarized.

Release source-only test references:

```sh
python3 -m unittest discover -s commercial/tools/tests -p 'test_*.py'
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

## Dia compatibility and setup

Dia's public product material confirms Chromium-based extension support, but does not document Native Messaging support or its macOS host-manifest directory. Treat `runtime.connectNative()` compatibility as unverified until Dia vendor documentation or an authorized isolated runtime confirms it. The loaded extension ID `pninhcnbaeplbfoojjgdbhhcjbgpafpe` matches the expected 32-character Chromium ID format; that does not prove Dia will launch a native host.

Only in an authorized isolated Dia profile, first verify Dia supports Native Messaging and determine its documented host directory. Then use `commercial/native-messaging/install_dia_host.sh <extension-id> <absolute-host-path> <verified-Dia-host-directory>`. Pair using the isolated Preview's Browser companion settings, then test status, polling, bounded fixture tasks, cancellation, reconnect and exact uninstall using `uninstall_dia_host.sh` with the same three arguments. The wrapper reuses the exact-origin installer and refuses to guess a directory. Do not use Chrome's registration directory unless Dia explicitly documents that location. No Dia registration, pairing or runtime acceptance has been performed here.

## Browser acceptance

Use only a disposable local fixture page or public non-authenticated test pages. Confirm active-tab inspection, sanitized title/URL, bounded relevant text, disabled controls, sensitive-field omission, active-tab identity, click verification, HTTP(S) navigation, opening a new tab, page scroll, stale element rejection, task progress, pause/resume/cancellation, reconnect and malicious page text treated as untrusted. Grant the optional tab-list permission only from its explicit popup button, then grant any per-site host permission individually. Confirm tab switching never reaches a site lacking permission. Include a multi-step task that the shared ObjectiveEngine independently verifies. Record failed first attempts and reruns with the exact build and extension ID.

Opening a new tab works without the optional `tabs` permission. If neither `tabs` nor the opened site's optional host permission is granted, Chrome may omit the tab's URL/title from the returned object; verify creation and keep page-level completion unverified until authorized observation is available.

Do not test password, payment, authentication, account, corporate or client workflows. Do not submit consequential forms. Native operation handlers support a bounded subset; report unsupported browser tasks honestly.

## Native desktop, Pointer, voice and recovery

Use only disposable local fixtures in the isolated Preview profile. Run the acceptance target only after reviewing its mode; `parity55` uses macOS accessibility/automation and must not be run on a managed profile. It now creates a unique private fixture, tracks only its own Finder window and TextEdit document names, and closes only owned fixtures. Record independent outcome checks, failures and reruns with the exact source and app build.

For Pointer, verify Show Me, Your Turn, Explain and Doing It modes; check the mode label, target halo, panel placement and panel omission when no safe placement fits. Confirm the overlay never captures input or focus, and test an offset second display, notch/no-notch layout, reduced motion, size/glow/trail settings and the disabled toggle. Do not capture unrelated content.

For the native application shell, audit that `Contents/Resources/Thozha.icns` is the official 1024×1024 icon, `CFBundleIconFile` selects it, the main process is regular (Dock-visible), Launch Services prohibits duplicate instances, and the Pointer helper remains accessory-only. Run `--ui-lifecycle-smoke` against the exact isolated build to verify close/reopen, minimize/restore, Island persistence and helper shutdown. Do not install over the existing Preview without explicit release authorization.

For voice, use disposable non-sensitive prompts in English, Tamil and Tanglish. Verify interruption, quiet speech, voice changes, reconnects and task completion/failure announcements. Use no real private transcripts or credentials. Text protocol tests do not replace microphone or speech acceptance.

For coding and persistence, authorize a disposable project folder and one configured provider, then test a multi-file change, failed test repair, independent build/test verification, cancellation and restart without duplicate execution. Inject persistence failures only against temporary data roots. Keep provider usage and artifact contents separate from user data.

For performance comparison, run equivalent objectives on Personal 5.5.1 and Preview with the same provider, system, permissions and fixture state. Record success rate, first-action/total latency, planner calls and recovery attempts; report median and p95. Do not infer superiority from a narrow scenario.

## Cleanup and rollback

For Chrome, unpair in Settings, then run `commercial/native-messaging/uninstall_chrome_host.sh <extension-id> <absolute-host-path>`. For Dia, use `uninstall_dia_host.sh <extension-id> <launcher-path> <verified-host-directory>` with the same explicit directory used at install. Both remove only an exact manifest match. Remove only acceptance fixtures/profile artifacts created by the run; preserve the dedicated Dia acceptance data root if the user wants the browser paired for continued testing. Preserve the existing Preview and Personal app/data. Roll back by restoring only the exact previous bundle when explicitly authorized; never replace Thozha Personal.

Chrome and Dia are separate browser acceptance targets. On 13 December 2026, Dia Native Messaging registration, popup pairing, app connection status, host reconnect and a disposable active-tab fixture action were verified on an explicitly authorized isolated profile. The latest build-only Preview used a dedicated acceptance data root and was not installed. App-originated planner tasks, live cancellation, provider-backed performance, voice, and signed-app acceptance remain open; the isolated profile has no reasoning provider configured.

Native macOS lifecycle smoke passed on 13 December 2026: regular activation, workspace close while the Dynamic Island remained visible, Launch Services reopen, minimize/restore, Pointer IPC, and helper shutdown. The official icon is embedded and independently bundle-audited. No reasoning API key is set in the isolated Preview (OpenAI/Anthropic report “Not set”); provider-backed browser, voice, coding and comparative-performance tasks remain blocked on authorized provider authentication.

The native Pointer acceptance harness also exercised all four presentation modes against a fresh blank TextEdit document: seven exact Accessibility hotspots, interrupted retarget and reduced-motion arrival passed, focus stayed in TextEdit, and the helper exited. Its evidence reports overlay targeting and frame timing; it does not substitute for human review of the overlay artwork or provider-driven desktop execution.

## Native macOS lifecycle and Dock branding

The Preview bundle must include the official `macos/Thozha.icns` resource, select it with `CFBundleIconFile`, remain a regular Dock application, and prohibit Launch Services duplicate instances. The `--ui-lifecycle-smoke` acceptance path uses disposable data and synthetic level updates; it verifies activation policy, workspace close while the Island remains visible, reopen, minimize/restore, Island screen rebuilds, Pointer IPC and helper shutdown. This smoke does not claim microphone, speaker, external provider or human voice acceptance. Use only `build_preview.sh --build-only` until an explicit install/release authorization is recorded.
