#!/bin/bash
# Builds the Rust shared core and invalidates any Swift product linked against an older copy.
# SwiftPM does not track the static library as an input, so without this a stale core can be linked.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$HERE/core-rs/target/aarch64-apple-darwin/release/libthozha_core.a"
# SwiftPM's `-lthozha_core` would otherwise select the Rust cdylib ahead of the
# intended static archive. Keep cdylib output for Windows, then remove only the
# macOS target copy before linking the Preview.
rm -f "$HERE/core-rs/target/aarch64-apple-darwin/release/libthozha_core.dylib"
MACOSX_DEPLOYMENT_TARGET=14.0 RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }--remap-path-prefix=$HOME=/thozha-build" cargo build --release --manifest-path "$HERE/core-rs/Cargo.toml" --target aarch64-apple-darwin
rm -f "$HERE/core-rs/target/aarch64-apple-darwin/release/libthozha_core.dylib"
for cfg in debug release; do
  for exe in ThozhaPreview ThozhaPackageTests.xctest ThozhaAcceptance; do
    p="$HERE/app/.build/arm64-apple-macosx/$cfg/$exe"
    if [ -e "$p" ] && [ "$LIB" -nt "$p" ]; then
      echo "build_core: core changed; removing stale $cfg/$exe"; rm -rf "$p"
    fi
  done
  p="$HERE/pointer/.build/arm64-apple-macosx/$cfg/ThozhaPointer"
  if [ -e "$p" ] && [ "$LIB" -nt "$p" ]; then
    echo "build_core: core changed; removing stale pointer $cfg"; rm -rf "$p"
  fi
done
