# Thozha release runbook (draft; not approval to distribute)

## Produce an auditable candidate

1. Use a clean checkout of the exact published checkpoint, the intended Apple SDK and recorded Xcode/Swift versions. Run the Swift regression suite and provenance gate. Do not package while source files are being edited.
2. Build the DMG with `commercial/tools/build_preview.sh --build-only --dmg`. Record the embedded checkpoint, bundle audit, architecture, local signer, entitlements, and the DMG digest. Verify the mounted bundle and its helper rather than assuming the staging bundle and DMG match. Reproducible here means a repeatable procedure and traceable source, not byte-identical signed images.
3. This produces a sandbox Preview DMG only. Keep it private. Do not use a checksum as proof of publisher identity or suggest that anyone disable Gatekeeper.

## Developer ID and notarization preparation

After commercial clearance, approval, and access to an Apple Developer team, provision Developer ID Application signing with restricted build access and authenticate notarization via a dedicated Keychain profile or narrowly scoped CI secret. Extend the official release pipeline to sign nested code inside out with hardened runtime, the approved entitlements, and Apple's timestamp service; do not modify a signed bundle afterward. Submit the final DMG using Apple's `notarytool`, require Accepted status, staple the ticket, validate it, and verify Gatekeeper assessment on a separate machine. Capture Apple Team ID and an approved designated requirement. The existing local, no-timestamp build-only path is not a substitute. Do not flip the commercial gate until production licensing and signing are wired in.

The Developer ID/notarization mechanics are prepared in `commercial/tools/build_preview.sh` and `commercial/tools/notarize_preview_dmg.sh`. When credentials exist, set `THOZHA_SIGN_IDENTITY` to the exact `Developer ID Application: Name (TEAMID)` identity and `THOZHA_NOTARY_PROFILE` to an already provisioned `notarytool` Keychain profile name. Build an isolated signed Preview+DMG with `commercial/tools/build_preview.sh --build-only --dmg`, audit the exact app, then run `commercial/tools/notarize_preview_dmg.sh <exact-app-path> <exact-dmg-path>`. The script refuses local identities, missing profiles, bundle audit failures, app/DMG executable/helper/checkpoint mismatches, non-Accepted notarization, failed stapling, or failed Gatekeeper assessment. It writes a separate `-notarized.dmg` and never overwrites the input. No Developer ID identity or notary profile is configured here, so this path is tested only for fail-closed behavior and structural invariants, not against Apple's service.

## Update requirements

No self-updater currently ships. Keep manual updates behind an authenticated distribution channel. An automated channel must separately authenticate feed metadata and downloaded assets; validate the expected bundle identifier, publisher/team identity, version, and notarization before replacing anything. Give availability errors a non-destructive fallback, reject rollback by default, retain a separately verified previous build, and test replay, a tampered or truncated download, interrupted install, and post-update launch. Do not change app data as part of an installer rollback. Select and review an updater before implementing network-triggered installation.

## Fresh-install and migration checklist

- Use a clean supported Apple Silicon Mac with no previous Preview credentials or permissions. Mount the approved DMG, install Preview, eject the DMG, and confirm Launch Services runs the installed copy.
- Verify first launch, keyboard-only onboarding, credential entry/denial, microphone opt-in, Safari Automation, helper launch, and relaunch. Test a restart and update independently. Reconfigure credentials rather than copying Keychain items.
- To migrate Preview JSON state, close all Preview instances, export and inspect with the documented [backup utility](BACKUP.md), then restore into a **new** location. Validate offline before choosing to move reviewed state into a vacant destination. Keep the original and backups; never merge with or overwrite Personal data. Backup artifacts are plaintext private data and exclude credentials and checkpoints.

## Remove Preview

Quit Preview, close the Pointer overlay, and move only `~/Applications/Thozha Preview.app` to Trash after confirming its bundle identifier is `com.vijayraghavan.thozha.preview`. Removing the bundle does not remove anything from Application Support or Keychain. Keep or export Preview data first. If you choose to erase it, separately review `~/Library/Application Support/Thozha Preview` and only the Preview-specific Keychain service; do not remove Personal's files, signing certificate, or unrelated keys. macOS permission grants are managed in System Settings. No automatic purge is shipped.
