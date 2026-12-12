# Parity A1 — native voice checkpoint

Build `b617a41`, Apple Silicon, installed at `~/Applications/Thozha Preview.app`.

| Check | Result |
| --- | --- |
| `swift test` in `commercial/app` | 53 passed, 0 failed (includes quiet-speech attenuation and socket accounting regressions) |
| `./tools/run_tests.sh` | 107 modules passed, 0 failed |
| `python3 commercial/tools/provenance_check.py` | Passed; 49 Swift files, no third-party packages detected |
| Release build and deep/strict code-signature verification | Passed; same designated requirement and bundle identifier as previous installation |
| Launch | macOS reported the installed process finished launching; workspace not verified (AX inspection returned `-25204`) |
| Short process sample | Five samples at 27–35 seconds: 0.0% CPU as reported by `ps`, RSS 25,504–26,928 KiB. Not a sustained or confirmed interactive idle benchmark. |
| Native Gemini speech, quiet speech, latency, interruptions, retry behavior, selected voice, and live provider/agent overlap | Not run on this installed build |
| Keychain prompts after this rebuild | Not verified; no authorization attempted or bypassed |

No audio, credential values, screenshots, or private conversation data were collected. The previous signed Preview bundle was backed up locally before install; Personal and its stable refs were unchanged. See [the parity execution plan](../PARITY-EXECUTION.md) for the consolidated human acceptance session.
