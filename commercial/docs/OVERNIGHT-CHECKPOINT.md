# Thozha overnight continuation checkpoint

Updated: 15 December 2026, 00:43 Asia/Kolkata
Branch: `codex/commercial-integration`
Last committed source: `27390ea`
Current tracked working tree: additional implementation/test changes uncommitted; preserve untracked `commercial/.build/`. The installed/running Preview remains `27390ea` pending this batch's commit and build.

## Current state

- The full Swift suite passed **367/367** after the PTT, wake-turn, execution-verification, wait/replan, trace-persistence, bounded-deduplication, redaction, configured-cooldown and prepared-audio-graph changes. Focused trace tests passed **6/6**, planner/cooldown tests **14/14**, and the voice/verification/planner/agent batch **66/66**. Runtime `sim-reliability` passed **6/6** with zero provider requests and zero desktop actions. `git diff --check` passes.
- A newer uncommitted correction batch now also memoizes `Observation.facts` safely across repeated checks/value copies, shares the stream-failure cleanup handler with an offline app self-test, and aligns native/extension sensitive-site policies on parsed host boundaries and explicit title phrases. After these edits, full Swift suite passed **370/370**; native privacy tests **8/8**; browser companion **35/35 Node + 4/4 local fixture**, Manifest V3 validation passes. Stream-failure injection passed with zero provider requests. The playback-only graph self-test selected a real non-default output device, started/stopped without scheduling audio, opened no mic, and made zero provider requests.
- Current edits cover `ComputerToolService`, voice authorization, `Objective`, `ExecutionDiagnostics`, task result redaction, bounded tool-ID deduplication, simulations, regression tests and this audit reconciliation.
- The Dia temporary host wrapper was removed from the active manifest through the official uninstall/install scripts. The exact previous host manifest was restored and `cmp` verified it; it again points to the verified native host. No fixture server process is running. The isolated fixture directory remains for investigation; no unrelated tab data was read or changed.
- Official build-only candidate `27390ea` passed provenance (144 Swift files, 0 third-party packages) and `audit_preview_bundle.py`. Main SHA-256: `0e47b45dbbf3bf3f92f7633f86bbf08c6f8384224ed5b517bb6efe56d0faa448`; Pointer SHA-256: `af3353953c55206a6c7d1a59f55e9612e162424feb00c8ec7341127499312c6f`. Installed at `~/Applications/Thozha Preview.app`; rollback `~/Applications/Thozha Preview.rollback-9fcf2dd-before-27390ea.app` is exact and independently audited. Current process PID 86410 runs that installed path with `--no-auto-listen`. The bundle contains the official 1024×1024 Thozha icon. Local signing only; no Team ID.
- Exact installed-bundle `--offline-smoke` passed: conversation/task reloads and bundled Pointer verified, with a disposable profile and no provider call, mic, or desktop action. Build candidate's `sim-reliability` passed 6/6, zero provider requests and desktop actions.
- Native acceptance previously verified a disposable TextEdit create/type/save by checking exact file bytes. Dia acceptance previously verified app-originated exact-origin localhost tab creation, cancellation before first action, pairing and reconnection. These acceptance facts are from the prior checkpoint and were not rerun in this turn.
- The Gemini development credential was only validated through the provider model-catalog endpoint; no generation/Live inference has been sent. Paid-tier eligibility remains unknown. The credential file and existing Keychain item remain unchanged.
- Microphone stays off. Human spoken acceptance needs Vijay. Current signing identity has no Developer ID Team ID; do not bypass Gatekeeper.

## Freebuff reconciliation

- **Verified:** AUD-01, 02, 03, 04, 05, 06, 09, 11, 12, 16. Regression evidence and classifications are recorded in `BETA-ISSUE-REGISTER.md`.
- **Not a defect:** AUD-08; the terminal deterministic-keypad path remains reachable by design.
- **Verified:** AUD-07 stream failure clears partial response (offline app injection); AUD-10 retry advice follows configured provider/model/fallback; AUD-13 fact cache reuses work across 700-control observations without contaminating copies; PRIV-002 host-boundary policy passes native and extension cases.
- **Remaining audit acceptance:** AUD-14 configured audio-device startup awaits actual non-default hardware; AUD-15 suspected cache interleaving remains unconfirmed and fail-closed.
- **Verified for playback-only setup; full duplex remains open:** AUD-14 prepares the connected graph before selecting output/input AudioUnits. The isolated installed-app test successfully started playback-only on a real non-default output with no buffers or mic capture.
- **Unconfirmed/deferred:** AUD-15 cache interleaving has only a fail-closed suspected failure and needs a concurrency reproduction; no misdirected action has been observed.
- **Other release gates:** no paid-safe real Gemini objective/page action, no human mic/wake/interruption acceptance, no visual Dynamic Island review. Firefox/Safari extension packaging is unsupported; native Accessibility is a separate path.

## Exact next steps

1. Review the uncommitted corrections and `git diff --check`, then commit/push the verified source/doc batch. Do not include `commercial/.build/`.
2. Run the official `commercial/tools/build_preview.sh --build-only` for that commit, audit once, preserve installed 27390ea as rollback, then install only the audited candidate and verify its exact process hash/checkpoint. Rerun the no-provider stream, reliability, audio-output and offline smoke injections on that exact candidate.
3. Reconcile remaining Beta items: INT-001 visual fallback, live Gemini page tasks, AUD-14 full-duplex/mic, AUD-15 concurrency, and human voice acceptance. Do not issue generation requests while no-charge eligibility is unknown.
4. Do not create a distributable DMG until functional acceptance is complete and valid Developer ID/notary credentials exist. Real Gemini inference additionally requires confirmed no-charge eligibility; microphone tests require Vijay.
5. Update the final report only after remaining engineering work and external gates are accurately reconciled.
5. Do not create a distributable DMG until functional acceptance is complete and valid Developer ID/notary credentials exist. Real Gemini inference additionally requires confirmed no-charge eligibility; microphone tests require Vijay.
6. Update the register and handoff after meaningful work. Create the final report only when remaining engineering work and external gates are accurately reconciled.

## Safe continuation

```sh
cd /Users/vijay-25589/Projects/Thozha-3.0
git status --short --branch
git rev-parse --short HEAD
cd commercial/app && swift test
```
