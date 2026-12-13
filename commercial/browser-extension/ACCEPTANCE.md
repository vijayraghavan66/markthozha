# Browser acceptance plan

## Safe setup

Run only during an explicitly coordinated idle testing window. No desktop input automation is part of this plan. Use only the disposable fixture at `http://127.0.0.1:18766/`; do not enumerate, observe, or change other tabs.

Start the local fixture when needed:

```sh
python3 -m http.server 18766 --bind 127.0.0.1 --directory commercial/browser-extension/fixtures
```

Before live testing, verify the loaded unpacked extension reports the current source version (`0.1.1`), Dia uses the exact native host origin `pninhcnbaeplbfoojjgdbhhcjbgpafpe`, and the matching Preview reports paired and connected. Browser host permission is user-gesture gated; grant only `http://127.0.0.1:18766/*` from Thozha's extension controls. Do not add a wildcard permission or edit browser profile permission stores directly.

## Live sequence

1. Create a new active tab at the fixture URL through the app's browser capability. Verify the returned tab is active and the URL matches the exact fixture URL.
2. After the fixture origin is granted, observe that tab through the extension API. Verify the title, `Toggle fixture`, and `Save note` are present. Verify the `One-time code` field and its value are absent.
3. Click `Toggle fixture` with the observed document token. Re-observe via the same tab API and independently verify `State: advanced` in the fixture DOM.
4. Start a second disposable task that fills `Disposable note` with `Acceptance note` and clicks `Save note`. Independently verify `State: Acceptance note` in the fixture DOM.
5. Start a separate task and cancel it before its first action. Verify no fixture state change occurred and the task ends as cancelled.
6. Verify reconnection by restarting only the native host connection through the approved Preview/browser workflow, then issue a fresh observe command and verify completion. Do not restart Dia or inspect unrelated tabs.
7. Confirm the two completed task IDs have independent terminal results and the cancelled task did not complete as success. Stop the fixture server after acceptance.

Steps 1–7 require live app/browser acceptance; source tests alone do not satisfy them. Steps involving natural-language planning also require an already configured, approved reasoning provider. A user must perform the site-origin permission gesture if the browser does not already have that exact grant.

## Automated source/API checks

Run from this directory:

```sh
npm test
npm run validate
```

These tests exercise protocol validation and mocked Chromium API calls. They do not claim Dia runtime compatibility, real native messaging, a live page action, or human acceptance.
