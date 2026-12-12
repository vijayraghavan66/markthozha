# Forensic baseline — 12 December 2026

This is a point-in-time inventory, not product acceptance. No Preview application was installed or launched during this inventory.

## Repository

- `commercial/foundation` HEAD: `00545ed41c2a0e60ca98912c1e4cfaf481b120e3`; `git ls-remote` confirmed the same head on `markthozha/commercial/foundation` at the time of inspection. `origin` points to the original upstream and must not be pushed to.
- `release/5.5` points to `3d457d6`; tag `v5.5.1` exists. Historical commits `4750063` and `102c1d4` exist. Presence is not proof of current functionality or provenance clearance.
- Pre-existing changes: modified `commercial/SBOM.json`; untracked `commercial/.build/` and `commercial/app/Info.plist`. Preserve and review separately.
- Numerous other worktrees exist; none were altered.

## Installed artifacts

- Personal: `~/Applications/Thozha.app`, bundle `com.vijay.thozha3`. Preserved.
- Neither canonical `~/Applications/Thozha Preview.app` nor `/Applications/Thozha Preview.app` exists. A separate `~/Applications/Thozha Preview 00545ed.app` and a hidden rollback bundle exist; neither was changed. No Preview process was observed.
- The numbered bundle reports build `00545ed`, executable `Thozha Preview`, bundle `com.vijayraghavan.thozha.preview`, and includes `Contents/Helpers/ThozhaPointer` and `Resources/license.pub`. Its deep strict signature verification passed. It has audio-input and Apple Events entitlements and a hardened runtime signature by the local `Thozha 3.0 Local Code Signing` certificate, with no Team ID. Its designated requirement uses the bundle identifier and local certificate root. This is not Developer ID notarization or evidence of Keychain access across rebuilds.
- The embedded build identifier is metadata; it does not independently prove that the executable was compiled from an unmodified commit.

## Validation and limitations

- `swift test` in `commercial/app`: 73 tests passed, according to the independent baseline run. The test target covers `ThozhaCore`; this is not direct acceptance of the Preview UI or AX execution.
- `commercial/tools/provenance_check.py`: passed according to the independent baseline run. This is not a clean-room or legal clearance.
- Existing evidence includes historical provider and application harness runs, but the current installed bundle, real microphone, user speech, pointer, in-app browser and concurrent voice/agents have not been accepted in this audit. No comparative Personal/Preview performance claim is supported by this inventory.
- The build pipeline originally replaced its destination application and could generate sandbox keys; use isolated destinations and review the script before invoking it. Do not overwrite the canonical installation for routine testing.
- Real speech, permissions, clean-machine distribution, provider terms, independent provenance/legal review, Developer ID signing and notarization remain separate gates. See `commercial/RELEASE-BLOCKERS.md`.

## First integration changes

- The microphone test now stops an active live session before it takes over the shared audio engine. Audio device selection and voice-processing failures are surfaced instead of silently continuing; these changes compile but have not been tested with a real microphone or Gemini session.
- Fixed skills reject invalid plans before dispatch, avoid guessing between duplicate exact labels, and require a newly observed expectation. Repeat actions whose result is unchanged can remain unverified; independent evidence for repeats remains a follow-up.
- `swift test` passed 75 tests after these changes. An isolated `build_preview.sh --build-only` produced a locally signed `00545ed-dirty` bundle; deep strict signature verification passed. It was not installed or launched. This validates packaging and signatures, not end-to-end functionality.
- The current background-agent verifier makes another model assess prior text; it does not independently inspect or run artifacts. Do not treat that verdict as independent verification. Persistence also needs review: a failed JSON load can fall back to defaults and task saves suppress errors. These are open engineering risks, not accepted behavior.
- The installed-app, provider, user-voice, browser, pointer, task ownership, persistence recovery, performance comparison and commercial acceptance matrix remains pending. No parity or release claim is made.

## Follow-on integration work

- Persistence: malformed/unreadable JSON is protected from fallback overwrite; task persistence failures are latched, surfaced in the workspace, and block unsafe automatic continuation. A supervisor marks an in-flight child non-resumable before dispatch and restores resumability only with a completed checkpoint. Disk failure and crash recovery have focused tests but have not been exercised against a real failing disk or a killed process.
- Agent artifacts: bounded workspace files are reopened and hashed; their contents are fenced as untrusted for an advisory reviewer. A model verdict no longer certifies the objective. Actual objective-specific independent verification is still required.
- Voice: transport starts before microphone capture, selected device UIDs must resolve, device and voice-processing failures are reported, and PCM decoding no longer assumes alignment. Real provider, natural microphone speech, active device-change recovery, and user acceptance remain pending.
- Guidance: unrelated changes and missing expectations cannot confirm a step; ambiguous controls are not guessed, disappeared targets clear the prior highlight, and a model assertion cannot certify the overall objective.
- `swift test --scratch-path /tmp/thozha-integrated-tests`: 83 passed. The isolated signed build's bundled Pointer helper independently returned `ready`, reported arrival at the requested (140, 120) point with reduced motion, and exited zero. This is a protocol smoke test, not proof of visible positioning, guide-mode user interaction, or in-app integration.
