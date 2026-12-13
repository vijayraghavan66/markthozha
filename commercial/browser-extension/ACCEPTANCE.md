# Browser acceptance plan

## Safe setup

Run only during an explicitly coordinated idle testing window. No desktop input automation is part of this plan. Use only the disposable fixture at `http://127.0.0.1:18766/`; do not enumerate, observe, or change other tabs.

Start the local fixture when needed:

```sh
python3 commercial/browser-extension/tools/fixture_server.py --port 18766
```

Before live testing, verify the loaded unpacked extension reports the current source version (`0.1.2`), Dia uses the exact native host origin `pninhcnbaeplbfoojjgdbhhcjbgpafpe`, and the matching Preview reports paired and connected. Browser host permission is user-gesture gated; grant only `http://127.0.0.1:18766/*` from Thozha's extension controls. Do not add a wildcard permission or edit browser profile permission stores directly.

## Live sequence

1. Create a new active tab at the fixture URL through the app's browser capability. Verify the returned tab is active and the URL matches the exact fixture URL.
2. After the fixture origin is granted, observe that tab through the extension API. Verify the title, `Toggle fixture`, and `Save note` are present. Verify the `One-time code` field and its value are absent.
3. Click `Toggle fixture` with the observed document token. Re-observe via the same tab API and independently verify `State: advanced` in the fixture DOM.
4. Start a second disposable task that fills `Disposable note` with `Acceptance note` and clicks `Save note`. Independently verify `State: Acceptance note` in the fixture DOM.
5. Start a separate task and cancel it before its first action. Verify no fixture state change occurred and the task ends as cancelled.
6. Verify reconnection by restarting only the native host connection through the approved Preview/browser workflow, then issue a fresh observe command and verify completion. Do not restart Dia or inspect unrelated tabs.
7. Confirm the two completed task IDs have independent terminal results and the cancelled task did not complete as success. Independently confirm outcomes with `curl --noproxy '*' http://127.0.0.1:18766/api/state`; the loopback server owns the expected state separately from the page observer. Stop the fixture server after acceptance.

Steps 1–7 require live app/browser acceptance; source tests alone do not satisfy them. Steps involving natural-language planning also require an already configured, approved reasoning provider. A user must perform the site-origin permission gesture if the browser does not already have that exact grant.

## Direct-API trigger constraint

The Dia profile permission is present, and its extension service worker has started. The installed Dia process does not expose a local DevTools/CDP listener. In the current app bridge, the extension can poll queued commands, report completion/progress, and accept task control, but it cannot create a new app browser task; `startBrowserExtension` is entered from app text/voice dispatch. Therefore live observe/click/task/cancel acceptance cannot be initiated from a headless script against this running app without either an app-provided task-submission API or the app's user-facing dispatch. The test plan does not bypass that boundary or claim the mocked worker tests are live Dia acceptance.

## Automated source/API checks

Run from this directory:

```sh
npm test
npm run validate
```

These tests exercise protocol validation, mocked Chromium API calls, and the loopback fixture state API. They do not claim Dia runtime compatibility, real native messaging, a live page action, or human acceptance.
