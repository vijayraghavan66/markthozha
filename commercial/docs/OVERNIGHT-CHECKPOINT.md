# Thozha overnight continuation checkpoint

Updated: 15 December 2026, 02:10 Asia/Kolkata
Branch: `codex/commercial-integration`
Latest pushed source: `80514b6`
Current tracked working tree: Firefox self-test launch correction uncommitted; preserve untracked `commercial/.build/`.

## Installed runtime

- Installed Preview source is `80514b6` at `~/Applications/Thozha Preview.app`; bundle audit passes. Main SHA-256 `5cf27e85d2b07d8c858ad1ee8fac78911675f92e2750ee78e391ad48985d1844`; Pointer SHA-256 `41dbe8c3853504c7916ba965a90471092fc2ee6e5847c4184cbb44da9e6df696`. Rollback `~/Applications/Thozha Preview.rollback-c360eb1-before-80514b6.app` is independently audited as c360eb1. No Thozha process is running at this checkpoint; relaunch with `--no-auto-listen` after the next install.
- Official build provenance passes (144 Swift files, no third-party packages); local signature only, no Team ID. No DMG has been created.
- Installed permission probe reports Screen Recording granted, Accessibility trusted, microphone not authorized. The local visual capture self-test captured only a disposable Thozha-owned fixture window, OCRed it locally, closed it, saved no image, and sent zero provider requests.
- Installed offline AppModel smoke, stream-failure cleanup, `sim-reliability` 6/6, and silent non-default playback graph setup pass. No provider generation or microphone capture was performed.

## Source and verification

- Latest complete Swift suite: **376/376**. Focused planner/visual recovery suite: **19/19**. Extension suite: **35/35 Node + 4/4 local fixture**, Manifest V3 validation passes.
- Recent corrections include PTT/wake-turn authorization, target-specific typing and click behavior, exact numeric proof, wait/reobserve, configured cooldown reporting, ordered async trace persistence, bounded deduplication, user-safe result redaction, observation fact caching, host-boundary privacy, prepared audio output, and bounded visual recovery for AX-missing press/click steps.
- Visual recovery requires explicit target authorization, Screen Recording, available Gemini, sensitive-app/page checks, consequential approval and fresh hit testing. It stops without replay when a dispatched action lacks fresh proof; at most three recovery requests per objective.
- Synthetic tests cover visual success with proof, no-proof no-replay, cancellation, cap and approval denial. No live screenshot/Gemini request has been made; the provider's no-charge vision eligibility is unknown.
- Firefox native AX test is ready in the source. It uses a temporary profile, file-only fixture, external HTTP proxy to a non-listening loopback port, and skips if Firefox is already running. Its launch path needs validation. Safari native AX acceptance remains open; do not enumerate existing user tabs or use the user's profile without a safe isolated path.

## Environment and external gates

- Dia's temporary host wrapper was removed using the official scripts; original host manifest restored byte-for-byte. No fixture server is running. Earlier Dia openTab/cancel/reconnect and TextEdit disk-verification evidence remains in prior handoff entries.
- Existing Gemini credential was validated only through model-catalog access. No model generation or paid API request occurred. The credential file and existing Keychain item are unchanged.
- Microphone permission remains unauthorized. Vijay must participate in full-duplex voice, interruptions and wake-word acceptance.
- Developer ID/notarization credentials are unavailable. Do not bypass Gatekeeper, MDM, TCC or other security controls.
- Codex automation tooling exists but no task-tracking automation was configured; platform rules prohibit automations that track one task to completion. This checkpoint plus the resume command below are the manual continuation mechanism.

## Exact next actions

1. Finish and verify the Firefox native AX fixture launch correction; run it only when there is no existing Firefox process. It must leave user profiles, pages and data untouched.
2. Run `git diff --check`, commit/push the test harness, then run the full Swift suite.
3. Build through `commercial/tools/build_preview.sh --build-only`, audit, preserve installed 80514b6 rollback, install the candidate, and run its offline smoke, permission probe and Firefox fixture.
4. Safari native AX, live Gemini page actions, live visual recovery and full-duplex voice remain acceptance items; use no paid API request and no microphone until human acceptance.
5. No distributable DMG until functional acceptance is complete and Developer ID/notarization are available. Keep final report open until remaining requirements are reconciled.

## Safe continuation

```sh
cd /Users/vijay-25589/Projects/Thozha-3.0
git status --short --branch
git rev-parse --short HEAD
cd commercial/app && swift test
```
