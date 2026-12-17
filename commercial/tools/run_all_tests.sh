#!/usr/bin/env bash
# One entry point for the commercial regression suite. Isolated: no app launch, no input automation, no screen capture.
set -euo pipefail
cd "$(dirname "$0")/.."
echo "== Swift =="; (cd app && swift test 2>&1 | tail -n 5)
echo "== Rust ==";  (cd core-rs && cargo test --quiet 2>&1 | tail -n 5)
echo "== Browser extension =="; (cd browser-extension && npm test --silent 2>&1 | tail -n 8)
echo "== Page-side runtime (headless, throwaway profile) =="; node app/Tests/BrowserRuntime/runtime.test.js | tail -n 6
