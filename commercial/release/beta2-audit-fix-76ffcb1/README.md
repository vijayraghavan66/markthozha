# Thozha Beta 2 Preview build 76ffcb1

Build-only arm64 Preview DMG from committed source `76ffcb1`. Minimum OS: macOS 14.0. The bundle audit and strict nested signature verification pass; `otool -L` shows no Rust core dylib dependency; `hdiutil verify` passes.

SHA-256 is in `SHA256`; `BUNDLE-AUDIT.json` records the exact app audit. This is a local signature without an Apple Team ID and is not notarized. `spctl --assess` rejects it. Do not bypass Gatekeeper. The candidate has not been installed or launched; the earlier `98bcdbd-dirty` candidate's user-initiated launch is recorded in the source audit.

The existing Beta 1 app and rollback were not changed.
