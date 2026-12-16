# Thozha Beta 2 Preview build cdb6ad7

Build-only arm64 Preview DMG from committed source `cdb6ad7`. Minimum OS: macOS 14.0. The exact app bundle audit and strict nested code-sign verification pass; `otool -L` shows no Rust core dylib dependency; `hdiutil verify` passes.

SHA-256 is in `SHA256`; `BUNDLE-AUDIT.json` records the app audit. This is a local signature without an Apple Team ID and is not notarized. `spctl --assess` rejects it. Do not bypass Gatekeeper. This candidate has not been installed or launched. The earlier `98bcdbd-dirty` candidate was opened by the user from its mounted DMG; see `commercial/docs/BETA2_SOURCE_AUDIT.md`.

The Beta 1 application and rollback archive remain untouched.
