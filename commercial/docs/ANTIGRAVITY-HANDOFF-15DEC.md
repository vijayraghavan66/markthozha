# Thozha Commercial — Antigravity Handoff (15 Dec, evening)

Captured 2026-12-15 (Asia/Kolkata). This is a factual continuation note, not a release certification.

## Checkpoint and workspace

- Repository: `/Users/vijay-25589/Projects/Thozha-3.0`
- Branch: `codex/commercial-integration`
- Remote: push only to `markthozha` (`https://github.com/vijayraghavan66/markthozha.git`). Never push `origin`.
- Source HEAD: `246f61b` (`Beta1: strip artifact fences, retry Gemini overload/transient, keep explicit browser-page objectives on planner path; onboarding checks evidence`), already pushed.
- Uncommitted work preserved in the working tree:
  - `commercial/app/Sources/ThozhaPreview/main.swift`: acceptance-only `--browser-dia-acceptance` launch path using real `AppPaths.default()` and normal `AppModel` (no offline fixture).
  - `commercial/app/Sources/ThozhaPreview/SelfTest.swift`: `browserDiaAcceptance(model:)` harness (real `BrowserExtensionEnvironment`, `GeminiProvider`, `ObjectiveEngine`, independent Dia tab check, diagnostics array in report).
  - `commercial/app/Sources/ThozhaCore/Objective.swift`: **bug fix** — `ObjectiveEngine.resolve` now accepts `searchbox`, `search box`, `search field`, `searchfield` role-qualified targets. This fixes the Amazon search failure below.
  - `commercial/app/Tests/ThozhaCoreTests/VerificationTests.swift`: regression assertion for `resolve("searchbox \"Search Amazon.in\"")`.
- Untracked: `commercial/release/` (old `beta1-57c344f` DMG). Preserve it; do not delete.
- The last `swift test --filter VerificationTests` and the `build_preview.sh --build-only` run were interrupted by the user. A fresh build is required before the next live run. Do not assume the fix is compiled into any existing temp bundle.
- No known Thozha Preview or acceptance process was intentionally left running after the interrupted build; check with `pgrep` before launching (kill leftover Preview to free the native-messaging socket).

## Verified evidence already completed

All from real runs on 2026-12-15, unless noted:

- Full Swift suite at HEAD `246f61b`: 444/444 pass (committed with `246f61b`).
- Background Supervisor execution: `THOZHA_USE_PREVIEW_CREDENTIALS=1 commercial/app/.build/debug/ThozhaAcceptance team-agents` exit 0. Two concurrent supervisors; children `development:done`, `verification:unverified`; ownership and artifact bytes verified; ~17s. Output: `/private/tmp/acc-team-agents.json`.
- Coding delegation: `THOZHA_USE_PREVIEW_CREDENTIALS=1 THOZHA_CODING_TOOL=codex commercial/app/.build/debug/ThozhaAcceptance coding` exit 0. `build_python` done (3 tests passed), `fix_bug` done (`calc.py` → `return a + b`, tests pass), `cancel` cancelled with no surviving processes. Output: `/private/tmp/acc-coding.json`.
- GUI onboarding evidence (OpenCode): `commercial/docs/evidence/onboarding-checks-2026-12-15/` (`ready.png`, `checks-initial.png`, `workspace-after-open.png`, AX dumps). Fresh profile `setup.json` had `completed: true`. Visually verified Checks/Ready/Open screens.
- Browser companion: extension v0.1.6 paired/connected (`native confirmed v0.1.6`), extension ID `pninhcnbaeplbfoojjgdbhhcjbgpafpe`, host permission granted for `https://www.amazon.in/*`. `observe` on Amazon.in succeeded inside the harness.

## Active work: real Amazon search through Dia

Harness command (after rebuilding the app with `bash commercial/tools/build_preview.sh --build-only`):

```bash
APP="<temp bundle>/Thozha Preview.app"
THOZHA_DEV_CREDENTIALS=1 timeout 120 "$APP/Contents/MacOS/Thozha Preview" --browser-dia-acceptance \
  > /private/tmp/thozha-browser-dia-report.out 2>/private/tmp/thozha-browser-dia-report.err
```

Before launch, keep Dia frontmost on an `https://www.amazon.in/` tab. Do not print the dev Gemini key. `usingDevelopmentCredentials` blocks Gemini inference in normal UI chat; the acceptance harness bypasses that by constructing `GeminiProvider(secrets: model.secrets, allowModelFallback: true)`. This is a harness only, not a fix for the normal app credential flow.

Last live run (before the fix): paired/connected true; planner called Gemini 3 times; all 3 actions failed. Diagnostics proved the failure was **Swift `BrowserEnvironmentError.staleTarget`** (not the extension): detail `staleTarget`, ms 0, failure `browser_target_stale`. Root cause: planner used role-qualified target `searchbox "Search Amazon.in"`; `ObjectiveEngine.resolve` had no `searchbox` prefix support, returned nil, and `BrowserExtensionEnvironment.perform` then threw `.staleTarget` from its element guard. The patch in `Objective.swift` fixes this. Re-run to confirm the action now reaches the extension (next likely checks: content-script observation TTL of 60s vs slow planner calls of ~17–45s, and Amazon's changing DOM after typing).

Report fields to check: `status`, `trace`, `diagnostics`, `independent_active_url`, `independent_ax_contains_results`, `planner_calls`, `elapsed_ms`. Existing report: `/private/tmp/thozha-browser-dia-report.json` / `.out` (old run) and `/private/tmp/thozha-browser-dia2.out` (diagnostics run). The current `independent_ax_contains_results` check is weak (Amazon home text can include “Add to cart”); tighten it to look for the query/results URL before treating it as proof of a completed search.

Next steps for browser acceptance:
1. Rebuild the app and run `VerificationTests` (or full suite later) to confirm the searchbox regression test passes.
2. Rerun `--browser-dia-acceptance` on an Amazon.in tab. If it fails, read `diagnostics[].detail` first. Check whether the failure is Swift-side (`staleTarget`, token mismatch) or extension-side (`tab_not_authorized`, `no_active_tab`, action failure, sensitive-page error).
3. If the extension is returning stale errors, reload the unpacked extension in Dia from `/Users/vijay-25589/Projects/Thozha-3.0/commercial/browser-extension` and confirm version v0.1.6 / connected.
4. On pass, save JSON + independent evidence under `commercial/docs/evidence/` and commit/push the harness, fix, and evidence.

## Remaining Beta 1 acceptance work

- Extend `SelfTest.heldOutObjectives` (currently 4 cases: `replace_and_save`, `followup_append`, `calculator_area`, `cancellation`) to 10 unfamiliar objectives with independent checks. Planned additions: TextEdit replace word Juniper→Cedar, Finder new folder, Finder list view, Finder column view, Calculator 84÷7=12, Finder move disposable file to Trash or nested-folder open. Run `--selftest heldout` with real dev credentials.
- Run native computer control and nested-folder discovery (`--selftest folders`, `--selftest native-matrix`, `ThozhaAcceptance folders`) on the current build and capture evidence.
- Assemble recovery, cancellation, progress, and responsiveness evidence (existing tests plus timings/first-progress/cancel results).
- Final regression: full `swift test --package-path commercial/app`, browser extension Node + Python tests, provenance gate, release-tool tests. Update docs/issue register/ledgers (`RELEASE-BLOCKERS.md`, `PROGRESS-LEDGER.md`, `BETA-ISSUE-REGISTER.md`) if behavior changed.
- Only after acceptance passes: commit/push, build final local-signed candidate through `commercial/tools/build_preview.sh --build-only --dmg` (or official pipeline), audit the built and mounted bundle, and place **exactly one** final DMG on `~/Desktop`. Check that no other Thozha installers remain there. Do not install the final candidate; do not claim notarization or stable/public-sale readiness.

## External blockers to preserve

- No Apple Developer ID / notarization. Local-signed build only; do not bypass Gatekeeper or alter Keychain ACLs.
- Normal GUI app cannot use Gemini from the dev credential store (`usingDevelopmentCredentials` intentionally blocks inference; Keychain prompt needs the login password). Keep this restriction; acceptance harnesses use the deployment dev credential store directly.
- Gemini `gemini-3.5-flash-lite` hit daily quota earlier; `GeminiProvider` fallback ladder includes `gemini-flash-lite-latest`, `gemini-3.1-flash-lite`, `gemini-2.5-flash-lite`. Planner calls have been slow (~17–45s) during fallback; this affects observation TTL and responsiveness evidence.

## Useful environment facts

- Dev key lives in `~/Library/Application Support/Thozha Preview/credentials.dev.json`; never print or log it.
- Dia is Arc-based; use AppleScript for active tab title/URL with `with timeout of 8 seconds`.
- Extension unpacked path: `/Users/vijay-25589/Projects/Thozha-3.0/commercial/browser-extension`. Native host manifest: `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.vijayraghavan.thozha.json` → `commercial/app/.build/arm64-apple-macosx/release/thozha-native-host`.
- Debug acceptance CLI: `commercial/app/.build/debug/ThozhaAcceptance` (modes: `team-agents`, `coding`, `folders`; inspect `Sources/ThozhaAcceptance/main.swift`).
- SUPERSEDED: ad-hoc `/private/tmp` helper binaries (`dumpall`, `axpress` and similar) were flagged by company security and removed. Do NOT recreate them or any similar utility. See `SECURE-HANDOFF-15DEC.md`.
- Build script: `bash commercial/tools/build_preview.sh --build-only` (prints a temp bundle path, currently `0.1.0/246f61b-dirty`).
