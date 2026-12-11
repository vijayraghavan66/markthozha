#!/usr/bin/env bash
# Reproducible Thozha test runner.
# Runs every tools/test_*.py as a dotted unittest module, each in its own
# process (modules patch globals), with the project venv and offscreen Qt.
# Usage: tools/run_tests.sh [pattern]   e.g. tools/run_tests.sh companion
set -uo pipefail
cd "$(dirname "$0")/.."
PY=.venv/bin/python
[[ -x "$PY" ]] || { echo "Missing $PY (python3.12 -m venv .venv && $PY -m pip install -r requirements.txt)"; exit 2; }
export QT_QPA_PLATFORM=offscreen
export THOZHA_INSTANCE_SOCKET="thozha-tests-$$"
pattern="${1:-}"
pass=0; fail=0; failed=()
for f in tools/test_*.py; do
  mod="tools.$(basename "$f" .py)"
  [[ -n "$pattern" && "$mod" != *"$pattern"* ]] && continue
  out=$(timeout 300 "$PY" -m unittest "$mod" 2>&1); rc=$?
  summary=$(printf '%s\n' "$out" | grep -E '^Ran [0-9]+ test' | tail -1)
  # Script-style checks run on import and report 0 unittest cases.
  if [[ $rc -ne 0 && "$summary" == "Ran 0 tests"* ]] && ! printf '%s\n' "$out" | grep -qE '^(FAIL|ERROR|Traceback)'; then
    out=$(timeout 300 "$PY" "$f" 2>&1); rc=$?; summary="script"
  fi
  if [[ $rc -eq 0 ]]; then pass=$((pass+1)); echo "PASS $mod ($summary)"
  else fail=$((fail+1)); failed+=("$mod"); echo "FAIL $mod ($summary)"
       printf '%s\n' "$out" | grep -E '^(FAIL|ERROR):' | head -5 | sed 's/^/     /'
  fi
done
echo "modules passed=$pass failed=$fail"
for m in "${failed[@]:-}"; do [[ -n "$m" ]] && echo "  failed: $m"; done
[[ $fail -eq 0 ]]
