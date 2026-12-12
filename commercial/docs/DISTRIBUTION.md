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
