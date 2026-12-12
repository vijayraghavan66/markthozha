# Distribution Plan — standalone macOS app

| Item | Plan | Status | Needs your approval or money |
|---|---|---|---|
| Self-contained runtime | Swift shell embeds a relocatable CPython (python-build-standalone, PSF licence) plus a locked wheel set inside `Thozha.app/Contents/Resources/engine`. No dependency on `~/Projects` or `.venv`. | Designed | — |
| Signing | **Apple Developer ID Application** certificate. The current `Thozha 3.0 Local Code Signing` certificate is self-signed and only works on your Mac. | Blocked | **Apple Developer Program, US$99/year**, enrolled as an individual or your business entity |
| Notarisation | `xcrun notarytool submit --wait`, then `stapler staple`. Requires Hardened Runtime with entitlements limited to audio input, Apple Events and accessibility use. | Designed | Same account |
| DMG | `hdiutil create -format ULFO`, signed and notarised | Designed | — |
| Credentials | Keychain (`SecItemAdd` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). The personal edition's `config/api_keys.json` plaintext storage won't be carried over. | Designed | — |
| Onboarding | First launch: enter API keys (with validation), then guided Microphone, Accessibility, Screen Recording (optional) and Automation permissions, each with a live status check | Designed | — |
| Updates | **Sparkle 2** (MIT), EdDSA-signed appcast over HTTPS | Designed | Hosting (GitHub Releases is free) |
| Backup/migration | Export/import a versioned `.thozhabackup` (conversations, memory, instructions, settings). Keys excluded. Imports from the personal edition's `memory/` go through a separate importer. | Designed | — |
| Uninstall | In-app "Remove all data": deletes `~/Library/Application Support/Thozha`, Keychain items and LaunchAgents, then shows the TCC reset command | Designed | — |
| Crash recovery | Shell watches the engine process and restarts it with a backoff. Task checkpoints already persist. Opt-in crash reports with no message content. | Designed | — |
| Privacy controls | Screen capture off by default, per-app exclusion list, local-only memory, retention settings | Designed | — |

The App Store isn't suitable: Accessibility-driven control of other apps doesn't fit sandboxing. Distribute directly with Developer ID.
