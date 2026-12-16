# Thozha Beta 2 — known limitations and acceptance gaps

Source and isolated tests do not establish signed-app or human acceptance. See [BETA2_SOURCE_AUDIT.md](BETA2_SOURCE_AUDIT.md) for findings, fixes and evidence; see [BETA2_MANUAL_ACCEPTANCE.md](BETA2_MANUAL_ACCEPTANCE.md) for the personal-Mac test procedure.

1. **Installation and distribution are blocked.** The Preview is locally signed with no Team ID and is not notarized. `spctl --assess` rejects the candidate. Do not bypass Gatekeeper. A user opened the prior fixed candidate directly from its mounted DMG; it ran at `98bcdbd-dirty`, but it was not installed and this does not establish Developer ID/notarization or release readiness.
2. **Live functional acceptance remains incomplete.** The managed Mac authorization does not cover installing or operating the app. Calculator/TextEdit, visual interaction, Pointer, voice, browser companion, live providers, stability and human acceptance remain pending on an authorized personal Mac.
3. **Clarification handling is incomplete in the Rust macOS loop.** A planner `ask` result ends as blocked rather than prompting the user for a reply.
4. **Calculator → TextEdit save remains unverified.** The prior 19 × 19 task verified Calculator, then failed the TextEdit save stage; no requested file was present. Beta 2 needs an independently verified requested path and exact file bytes, plus confirmation the new document remains open. Follow the compound task in `BETA2_MANUAL_ACCEPTANCE.md` only on an authorized personal Mac.
5. **MCP timeout handling is incomplete.** The macOS reader can block in `FileHandle.availableData` past its advertised deadline. Do not rely on timeout behavior for a nonresponding server; a bounded reader/teardown fix and fixture test are required.
6. **Shell is intentionally unavailable.** The command runner does not have an OS-enforced sandbox and currently accumulates output before truncation. Routing is disabled on macOS and Windows until confinement, bounded output and process cleanup are implemented and tested.
7. **Windows remains source-only.** WPF and adapters were not compiled or run. An offline Rust cross-build attempt on this Mac stopped in `ring` because Windows/MSVC headers (`assert.h`) are not available; `.NET` is also absent. Validate on the personal Windows laptop without assuming the source builds.
8. **Android remains deferred.** No Android runtime or approval acceptance was performed.
9. **Voice control gap.** The Activity controls and offline spoken stop/pause/resume/correct paths are implemented in source, but live voice steering and human acceptance of Beta 2 tasks remain pending.
10. **Visual grounding/licensing.** The default preferred local models are listed in source; Deixis weights remain user-installed and their licence is unverified. Do not package them as a commercial default.
11. **Verifier independence.** The final verifier uses the selected reasoning provider with a separate prompt and fresh observation, rather than an independent verifier model.
12. **Input portability.** Some keyboard shortcuts use ANSI key codes; non-ANSI layouts need authorized human acceptance. Visual text replacement also uses select-all and can be destructive outside a verified text field.
13. **Takeover permissions.** Global mouse/keyboard takeover detection may need Input Monitoring on some macOS versions; without it, rely on the in-app stop control and Esc behavior that is actually verified on the target system.

No public-beta, legal, provider-terms, payment, Developer ID or notarization gate is claimed complete.
