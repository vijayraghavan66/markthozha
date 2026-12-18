#!/usr/bin/env bash
# One entry point for the commercial regression suite. Isolated: no app launch, no input automation, no screen capture.
# Every suite is reported as PASS / FAIL / SKIP with a count. A required suite can never skip silently:
# the page-side runtime test is REQUIRED by default (REQUIRE_RUNTIME=0 downgrades it to an explicit SKIP).
# Exit status is non-zero if any suite FAILs, or any required suite is SKIPped.
cd "$(dirname "$0")/.."
export REQUIRE_RUNTIME="${REQUIRE_RUNTIME:-1}"
RESULTS=(); FAILED=0
summarize() { # real counts from the saved logs, never a doc-test or empty-suite line
  case "$1" in
    Swift) grep -E "Executed [0-9]+ tests" /tmp/thozha-swift.log | tail -1 | sed 's/^ *//' ;;
    Rust) awk '/test result:/ {p+=$4; f+=$6} END {print p " passed, " f " failed (all targets)"}' /tmp/thozha-rust.log ;;
    "Browser extension") n=$(grep -E "^ℹ tests [0-9]+" /tmp/thozha-ext.log | awk '{print $3}'); [ -n "$n" ] || n=$(grep -E "^# tests [0-9]+" /tmp/thozha-ext.log | awk '{print $3}'); p=$(grep -E "^Ran [0-9]+ tests" /tmp/thozha-ext.log | awk '{print $2}'); echo "${n:-0} node tests, ${p:-0} python tests" ;;
    "Acceptance harness") echo "manifest + verifier self-test" ;;
    *) echo "$(grep -c '^ok' /tmp/thozha-rt.log 2>/dev/null) checks ok" ;;
  esac
}
run() { # name, command...
  local name="$1"; shift
  local out; out="$("$@" 2>&1)"; local rc=$?
  if [ $rc -ne 0 ]; then RESULTS+=("FAIL  $name"); FAILED=1; echo "$out" | tail -n 25
  elif echo "$out" | grep -q '^SKIP'; then
    if [ "$REQUIRE_RUNTIME" = "1" ] && [ "$name" = "Page-side runtime" ]; then RESULTS+=("FAIL  $name (skipped but required)"); FAILED=1
    else RESULTS+=("SKIP  $name: $(echo "$out" | grep '^SKIP' | head -1)"); fi
  else RESULTS+=("PASS  $name: $(summarize "$name")"); fi
}
run "Swift"             bash -c 'set -o pipefail; cd app && swift test 2>&1 | tee /tmp/thozha-swift.log | tail -n 5; ! grep -Eq "error: -\[|Executed [0-9]+ tests?, with [1-9][0-9]* failures?|\(unexpected\)? *: *failed" /tmp/thozha-swift.log && grep -Eq "Executed [0-9]+ tests?, with 0 failures \(0 unexpected\)" /tmp/thozha-swift.log'
run "Rust"              bash -c 'cd core-rs && cargo test --quiet 2>&1 | tee /tmp/thozha-rust.log | tail -n 5; ! grep -Eq "FAILED|[1-9][0-9]* failed" /tmp/thozha-rust.log && grep -q "test result: ok" /tmp/thozha-rust.log'
run "Browser extension" bash -c 'cd browser-extension && set -o pipefail; npm test --silent 2>&1 | tee /tmp/thozha-ext.log | tail -n 8; grep -Eq "^ℹ fail 0|^# fail 0$" /tmp/thozha-ext.log'
run "Page-side runtime" bash -c 'node app/Tests/BrowserRuntime/runtime.test.js 2>&1 | tee /tmp/thozha-rt.log; exit ${PIPESTATUS[0]}'
run "Complex-site runtime" bash -c 'node app/Tests/BrowserRuntime/complex.test.js'
run "Acceptance harness" bash -c 'python3 acceptance/run_benchmark.py --self-test'
echo; echo "== Suite summary =="; printf '%s\n' "${RESULTS[@]}"
exit $FAILED
