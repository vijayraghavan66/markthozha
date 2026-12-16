# Thozha Beta 2 — remaining gaps and acceptance status

Source and isolated tests do not establish signed-app or human acceptance. See [BETA2_SOURCE_AUDIT.md](BETA2_SOURCE_AUDIT.md) and the personal-Mac procedure in [BETA2_MANUAL_ACCEPTANCE.md](BETA2_MANUAL_ACCEPTANCE.md).

1. **Current build is not installed or launched.** The managed device's policy does not permit installation. The local Preview signature has no Team ID and is not notarized; `spctl --assess` rejects it. Do not bypass Gatekeeper.
2. **The manual launch applies to an older candidate.** The user opened `98bcdbd-dirty` from a mounted DMG; it is not the current final DMG. That launch is recorded separately from automated acceptance.
3. **Calculator → TextEdit needs live acceptance.** The earlier 19 × 19 task verified Calculator but failed its TextEdit save stage and left no requested file. A typed, bounded, symlink-safe exact-path/content gate now blocks final success without proof, and the engine replans after an incomplete save. The full task still must pass on an authorized personal Mac.
4. **Clarification flow is implemented but not live-accepted.** The task checkpoints and pauses, displays a question/reply field, then resumes the same task with the answer. UI behavior and recovery after real planner questions need a personal-Mac run.
5. **MCP timeout/cancellation are implemented and fixture-tested.** Slow initialization/tool calls time out, cancellation terminates the configured child, and Offline mode stops MCP clients. Real configured servers have not been exercised in the application.
6. **Shell remains disabled.** No OS-enforced sandbox exists. The shell runner and its unbounded output path must not be re-enabled until sandboxing, bounded output and child-process cleanup are implemented and tested.
7. **Windows source remains uncompiled.** WPF and adapters have not been built or run. The Mac's offline Rust cross-build stopped because Windows/MSVC headers (`assert.h`) are absent; `.NET` is also unavailable here. Windows runtime work is paused at the user's request.
8. **Android remains deferred.** No Android runtime or approval acceptance was performed.
9. **Other live macOS gaps remain pending:** onboarding, Gemini Live, screen understanding, native control, multi-app task recovery, browser companion, voice interruption/correction, approvals, Offline egress, emergency stop, stability and human acceptance.
10. **Verifier independence.** Final task verification still uses the selected reasoning provider with a fresh observation, rather than an independent verifier model.
11. **Visual grounding/licensing.** Deixis weights remain user-installed and their licence is unverified; do not package them as a commercial default.
12. **Input portability and takeover.** Some keyboard shortcuts use ANSI key codes. Global mouse/keyboard takeover may need Input Monitoring on some macOS versions. Verify on the authorized personal Mac.

No public-beta, legal, provider-terms, payment, Developer ID or notarization gate is claimed complete.
