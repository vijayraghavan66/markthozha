#!/bin/bash
# Builds the Rust shared core and invalidates any Swift product linked against an older copy.
# SwiftPM does not track the static library as an input, so without this a stale core can be linked.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$HERE/core-rs/target/aarch64-apple-darwin/release/libthozha_core.a"
cargo build --release --manifest-path "$HERE/core-rs/Cargo.toml" --target aarch64-apple-darwin
for cfg in debug release; do
  for exe in ThozhaPreview ThozhaPackageTests.xctest ThozhaAcceptance; do
    p="$HERE/app/.build/arm64-apple-macosx/$cfg/$exe"
    if [ -e "$p" ] && [ "$LIB" -nt "$p" ]; then
      echo "build_core: core changed; removing stale $cfg/$exe"; rm -rf "$p"
    fi
  done
done
