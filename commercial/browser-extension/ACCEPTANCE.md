# Browser acceptance plan

## Safe setup

Run only in the explicitly enabled headless Preview test mode. No physical desktop input is part of this plan. Test tasks open a new active fixture tab through `chrome.tabs.create` and operate only on `http://127.0.0.1:18766/`; do not enumerate, observe, or change any other tab.

Start the local fixture when needed:

```sh
python3 commercial/browser-extension/tools/fixture_server.py --port 18766
```

Before live testing, verify the loaded unpacked extension reports the current source version (`0.1.6`), Dia uses the exact native host origin `pninhcnbaeplbfoojjgdbhhcjbgpafpe`, and the matching Preview reports paired and connected. Browser host permission is user-gesture gated; grant only `http://127.0.0.1:18766/*` from Thozha's extension controls. Do not add a wildcard permission or edit browser profile permission stores directly.

## Live sequence

1. Create a new active tab at the fixture URL through the app's browser capability. Verify the returned tab is active and the URL matches the exact fixture URL.
2. After the fixture origin is granted, observe that tab through the extension API. Verify the title, `Toggle fixture`, and `Save note` are present. Verify the `One-time code` field and its value are absent.
3. Click `Toggle fixture` with the observed document token. Re-observe via the same tab API and independently verify `State: advanced` in the fixture DOM.
4. Start a second disposable task that fills `Disposable note` with `Acceptance note` and clicks `Save note`. Independently verify `State: Acceptance note` in the fixture DOM.
5. Start a separate task and cancel it before its first action. Verify no fixture state change occurred and the task ends as cancelled.
6. Verify reconnection by restarting only the native host connection through the approved Preview/browser workflow, then issue a fresh observe command and verify completion. Do not restart Dia or inspect unrelated tabs.
7. Confirm the two completed task IDs have independent terminal results and the cancelled task did not complete as success. Independently confirm outcomes with `curl --noproxy '*' http://127.0.0.1:18766/api/state`; the loopback server owns the expected state separately from the page observer. Stop the fixture server after acceptance.

Steps 1–7 require live app/browser acceptance; source tests alone do not satisfy them. Steps involving natural-language planning also require an already configured, approved reasoning provider. A user must perform the site-origin permission gesture if the browser does not already have that exact grant.

## Direct-API test harness

The Preview build provides an owner-authorized browser acceptance API only when explicitly launched with both `--browser-acceptance` and `--browser-acceptance-headless`. It is disabled in normal and Commercial launches. It reuses the existing private native-messaging Unix socket, browser task store, `startBrowserExtension`, `BrowserExtensionEnvironment`, `ObjectiveEngine`, Gemini planner, cancellation, and progress path. The test environment is pinned to `http://127.0.0.1:18766`; the acceptance environment rejects other origins, tab enumeration/switching and code execution.

The API writes a fresh owner-only `browser-acceptance-auth.json` token file in the Preview data directory. The CLI reads it without printing the token. Example:

```sh
commercial/tools/build_preview.sh --build-only
# Start the built ThozhaPreview executable with:
# --browser-acceptance --browser-acceptance-headless
swift run --package-path commercial/app ThozhaAcceptance acceptance-run "Click Toggle fixture, fill Disposable note with Acceptance note, then click Save note and verify the result."
swift run --package-path commercial/app ThozhaAcceptance acceptance-submit-paused "Click Toggle fixture"
swift run --package-path commercial/app ThozhaAcceptance acceptance-run-cancel-after-first-action "Fill Disposable note with a cancellation marker, then save it."
swift run --package-path commercial/app ThozhaAcceptance acceptance-status task_ID
swift run --package-path commercial/app ThozhaAcceptance acceptance-cancel task_ID
swift run --package-path commercial/app ThozhaAcceptance acceptance-reconnect
curl --noproxy '*' http://127.0.0.1:18766/api/state
```

The paused submission verifies cancellation before the first browser command; it does not open a tab or touch the fixture. `acceptance-run-cancel-after-first-action` arms cancellation before dispatch and trips at the first completed browser action boundary, avoiding a client-polling race that could allow a later action to finish. API submissions are authenticated by a per-run owner token (0600 file under the 0700 Preview data directory), limited to 12 per minute, and serialized against other interface tasks. Status responses omit objectives, page text, action labels and task result strings. The reconnect command cycles the app socket only when no browser task is active, then requires a newer extension poll sequence. The CLI and service require an already configured Gemini key, a paired/connected Dia extension, and the exact fixture permission.

## Automated source/API checks

Run from this directory:

```sh
npm test
npm run validate
```

These tests exercise protocol validation, mocked Chromium API calls, owner-token authentication, and the loopback fixture state API. They do not claim Dia runtime compatibility, real native messaging, a live page action, or human acceptance.
