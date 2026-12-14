# Preview distribution and release status

This describes the native Swift Preview at the current development checkpoint. It is not a public release or proof that the application has passed clean-install acceptance. The older design for a Python engine does not describe this app.

See the [release runbook](RELEASE-RUNBOOK.md) for developer-signing preparation, clean-machine acceptance, migration and removal steps.

## What exists

- `commercial/tools/build_preview.sh --build-only` compiles the Swift app and Pointer helper, runs the provenance check, signs a temporary application bundle with the configured local identity, and verifies its signature. It requires an existing sandbox public key. It does not install the app or create a vendor key.
- The generated bundle targets Apple Silicon and declares macOS 14 or later. The helper and sandbox public verification key are bundled. Whether a particular OS version and a clean machine work remains an acceptance test.
- `commercial/tools/audit_preview_bundle.py <path-to-app>` gives a read-only JSON report of bundle identity, executable and helper hashes, signature verification, required entitlements and signing identity. It does not establish notarization, runtime behavior, legal provenance or the absence of embedded secrets.
- `--build-only --dmg` creates a development DMG and SHA-256 file in the temporary build output. The hash detects accidental change only; independently authenticate its source. The DMG is not a notarized installer or a clean-machine acceptance result.
- The default non-build-only script path replaces the destination Preview bundle. Do not use it for ordinary development; preserve Personal, Preview data and rollback bundles. The build-only path is the current workflow.
- Credentials are stored under the Preview-specific Keychain service; conversations and other local Preview state use `~/Library/Application Support/Thozha Preview`. No Personal data import is automatic.

## Release gates still open

| Area | Current limitation |
|---|---|
| Signing and notarization | Local development identity only; Developer ID signing, notarization and stapling are not in place. No Apple Team ID is evidence of a release signature. |
| Commercial edition | The build script deliberately blocks commercial-labeled builds until production licensing and signing are integrated. Preview embeds a sandbox verification key. |
| Installer | Development DMG creation exists; verify its contents, signature and behavior on a clean supported Mac before beta distribution. |
| Updates | No integrated secure update channel or tested rollback. No particular update library has been selected. |
| Backup and migration | A developer-only offline backup utility exists; see [BACKUP.md](BACKUP.md). Encrypted backup, in-app restore, safe live migration and Personal import are not implemented. |
| Removal | A tested in-app remove-all-data or uninstaller is not established. Do not assume deleting the app removes its data or Keychain entries. |
| Release compliance | Provenance, legal and employment-IP review, provider commercial terms, business and payment requirements, privacy and security review, and explicit launch approval remain open. |
| Product acceptance | Real-microphone conversation, live application control, Pointer behavior, resource use, clean-install and extended stability still require evidence for the candidate. |

A valid local signature or a matching bundle identifier does not establish Developer ID signing, notarization, Keychain authorization across rebuilds, or product readiness. Do not publish a Preview build as a production release.

## Closed-beta artifact assessment — f39c7aa (14 December 2026)

- The official pipeline now strips Swift debug sections from both bundled executables before signing. The independent bundle auditor rejects absolute home-directory paths in the main executable or Pointer helper. Regression coverage verifies detection. The f39c7aa DMG was mounted read-only and scanned: zero embedded `/Users` or `/home` paths, zero credential/private-data filenames, and zero common API/private-key patterns; the bundle audit passes.
- Persistent artifact: `commercial/build/Thozha-Preview-0.1.0-f39c7aa.dmg`; SHA-256 `93a0da2c5a5fb1fe5092a1eda02f39aaaae542fda1c02c643e4e44abfe090aa4`. `hdiutil verify` succeeds. Launching the packaged app in offline-smoke mode passed its isolated AppModel/Pointer/task-store checks, but macOS printed `sandbox_extension_issue_file_to_process failed` for the app on the mounted image.
- Gatekeeper assessment (`spctl --assess --type execute --verbose=4`) **rejected** this locally signed/no-Team-ID app. Do not distribute this DMG to friends or ask them to disable Gatekeeper. Closed-beta distribution is blocked until Developer ID signing and notarization are available, followed by clean-machine Gatekeeper, onboarding and first-launch acceptance.
- `commercial/tools/notarize_preview_dmg.sh` is prepared and covered by fail-closed release-tool tests. It requires an exact Developer ID Application identity and a preconfigured Keychain notary profile, audits the app and DMG as matching artifacts, requires Apple's `Accepted` result, staples/validates a separate DMG, and runs Gatekeeper assessment. It has not been run against Apple because those credentials are not available.
- Installed Preview is f39c7aa, local-signed, running with auto-listening disabled. Rollbacks `6d0acf7`, `1e12e98`, and `e1db342` are preserved. The user's existing Preview data path remains unchanged. This is a verified development candidate, not a distributable closed-beta package.
- Still unverified on a fresh profile: onboarding, Gemini key validation/expiry UX, denied Accessibility/Screen Recording/Microphone flows, all Settings persistence, actual customer diagnostic export, and full first-launch setup. Live human voice/visual testing and provider-dependent Dia page actions are also outstanding. Current source check/test suites pass; see `SESSION-HANDOFF.md` for exact counts and live Dia bridge evidence.


## Latest candidate 08482b2

- The clean candidate DMG is `commercial/build/Thozha-Preview-0.1.0-08482b2.dmg`, SHA-256 `4415829c95744886906bd80b8561d632bcaa132e557c09f2186161381683f02b`. Its mounted app audit and privacy/path scan pass. `spctl --assess --type execute` rejects it because it is local-signed without a Developer ID Team ID.
- The installed app remains f39c7aa, which contains the same app code and the path-stripping fix. The 08482b2 commit changes only docs and packaging/signing-preparation tools; the candidate is not distributed.
- Closed beta remains blocked: the installer, first-launch UX, API-key UI, permission denials and customer diagnostic export have not passed a fresh-profile UI acceptance. Do not bypass Gatekeeper.
