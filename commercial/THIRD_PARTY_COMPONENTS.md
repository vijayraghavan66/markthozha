# Third-party components — Thozha Beta 2

Machine-readable list: `commercial/SBOM.json` → `vendored_sources` (generated and enforced by `commercial/tools/provenance_check.py`; the gate fails if a vendored file's licence notice is missing).

## Vendored source (compiled into Thozha)

| Thozha file | Upstream | Revision | Licence | Changes |
|---|---|---|---|---|
| `app/Sources/ThozhaCore/ThirdParty/FreefallMapping.swift` | walidboulanouar/freefall `app/Sources/FreefallCore/Mapping.swift` | 6066e577 | MIT | none |
| `app/Sources/ThozhaCore/ThirdParty/FreefallKeys.swift` | freefall `FreefallCore/Keys.swift` | 6066e577 | MIT | none |
| `app/Sources/ThozhaCore/ThirdParty/FreefallEventPlan.swift` | freefall `FreefallCore/EventPlan.swift` + `MouseButton`/`Command` subset of `Commands.swift` | 6066e577 | MIT | `Command` narrowed to `InputCommand` (OS-input cases only) |
| `app/Sources/ThozhaCore/ThirdParty/FreefallFrameGate.swift` | freefall `FreefallClient/FrameGate.swift` | 6066e577 | MIT | none |
| `app/Sources/ThozhaAX/ThirdParty/FreefallEventPoster.swift` | freefall `FreefallClient/EventPoster.swift` | 6066e577 | MIT | event tag renamed; ANSI key lookup replaces layout-aware lookup |
| `app/Sources/ThozhaAX/ThirdParty/FreefallDisplays.swift` | freefall `FreefallClient/Displays.swift` | 6066e577 | MIT | import renamed; `DisplayInfo` helper removed |
| `app/Sources/ThozhaCore/ThirdParty/SpacediveTakeover.swift` | abuzar0013/spacedive `Sources/Spacedive/Takeover.swift` | 01903331 | MIT | types made `public` |

## Rust crates (statically linked shared core, `commercial/core-rs`)

| Crate | Licence | Purpose |
|---|---|---|
| serde, serde_json | MIT OR Apache-2.0 | FFI JSON encoding |
| regex (+ regex-syntax, regex-automata, memchr, aho-corasick) | MIT OR Apache-2.0 | redaction, shell risk rules |

Exact versions are pinned in `core-rs/Cargo.lock`. Notice obligation is met by the MIT text shipped in the app bundle notices (Codex: confirm the bundle includes it).

## Translated (Swift ports of upstream logic, attributed in-file)

| Thozha symbol | Upstream | Revision | Licence |
|---|---|---|---|
| `DeixisFormat` (`ThozhaCore/Beta2/VisualGrounding.swift`) | EschatiaLabs/localdive `src/localdive/grounding/deixis.py`, `_mapping.py` | adacae51 | Apache-2.0 |
| `LocalRuntimeProbe` model choice (`ThozhaCore/Beta2/LocalRuntime.swift`) | localdive `providers/ollama.py`, `docs/models.md` `balanced` profile | adacae51 | Apache-2.0 |

## Evaluated, not incorporated

| Project | Revision | Licence | Reason |
|---|---|---|---|
| gklab/MacWork | 3e381e7a | Apache-2.0 | Python engine + Swift helper; overlaps Thozha's existing verified AX stack. Would add a second runtime. Design consulted only. |
| Steelman-Labs/open-skydive | 660e0267 | Apache-2.0 | Python app; depends on Dexter submodule (separate terms). Streaming-correction design informed `AutonomousLoop.amend`. No code copied. |
| Dexter (open-skydive submodule) | — | Not verified | Licence/weights terms not confirmed; excluded. |
| Freefall Python brain, Spacedive Gemini Live client | — | MIT | Thozha's existing Gemini Live client is already accepted; replacing it would regress Beta 1. |

## Model weights (NOT bundled — downloaded by the user through Ollama)

| Model | Use | Terms |
|---|---|---|
| `mertkayacs/deixis-4b:q4_k_m`, `deixis-0.8b` | local visual grounding | **Unverified** — must be confirmed before any commercial default/redistribution (see BETA2_KNOWN_LIMITATIONS.md) |
| `qwen3.5:4b` (or other user-chosen tag) | local reasoning | Qwen licence of the chosen model; user-installed |

Licence texts: `commercial/licenses/` (`freefall-LICENSE`, `spacedive-LICENSE`, `localdive-LICENSE-Apache-2.0`, `macwork-LICENSE-Apache-2.0`, `open-skydive-LICENSE-Apache-2.0`). None of the Apache projects ship a NOTICE file at the inspected revisions.

## Rust crates added for the shared core (agent HTTP client, companion crypto)

All are statically linked into `libthozha_core`. Declared licences (from `cargo metadata`) are
recorded per crate in `SBOM.json`: MIT / Apache-2.0 dual (majority), Unicode-3.0 (icu_*, tinystr,
litemap, zerovec family), ISC (rustls-webpki, untrusted, ring: Apache-2.0 AND ISC), BSD-3-Clause
(subtle), CDLA-Permissive-2.0 (webpki-roots data). No copyleft crates. Android code is deferred to Beta 2.1.

## Windows app NuGet packages (Beta 2; source-only, not yet built)

| Package | Licence | Use |
|---|---|---|
| NAudio.Wasapi 2.2.1 (Mark Heath) | MIT | WASAPI capture/playback |
| System.Speech 8.0.0 (Microsoft) | MIT | Offline STT/TTS (on-device Windows engines) |
| System.Security.Cryptography.ProtectedData 8.0.0 (Microsoft) | MIT | DPAPI credential storage |

.NET 8 runtime/WPF (MIT) is bundled self-contained. Inno Setup (build tool, not redistributed) has its own licence.

## Beta 3 browser (WKWebView, Apple system framework)
- Aether (https://github.com/Worth-Doing/aether, MIT, rev d9ebeb953ab1098bfcc99193c16d421b231809b5): WKWebView observation, zoom, find and content-extraction patterns adapted in `ThozhaPreview/BrowserEngine.swift`. Note: its README declares MIT but the repository has no LICENSE file; confirm before public release.
- Circa (MIT, rev 4ab4a96), Vane (MIT, rev 973849a; requires macOS 26, ~190k lines): inspected, no code copied.
- Chord (README: source-available, no licence granted): excluded. BrowserOS (Chromium fork): not cloned.
