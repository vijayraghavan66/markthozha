# Credits and Licenses

Thozha is developed and maintained by **Vijay Raghavan P**.

Thozha incorporates and modifies third-party open-source work. This file
records that work and the obligations that come with it. The full provenance
ledger, with reviewed commits, is in
[`docs/THOZHA_3_PROVENANCE.md`](docs/THOZHA_3_PROVENANCE.md).

## Incorporated code

### Mark LVIII — by FatihMakes

- Source: <https://github.com/FatihMakes/Mark-LVIII> (upstream `main` at
  `87ae1c6c50acbbee19020fe646b0f04512a70635`).
- Copyright © 2026 FatihMakes.
- License: Creative Commons Attribution-NonCommercial 4.0 International
  (CC BY-NC 4.0). The full license text is in [`LICENSE`](LICENSE).
- Role: Thozha's application base (voice session, HUD, plugin loader, many
  actions) was derived from Mark LVIII.
- **Modifications:** extensively modified by Vijay Raghavan P, including
  rebranding to Thozha, the native macOS app and Dynamic Island, persistent
  multi-conversation memory, the task supervisor and child agents, the
  semantic desktop agent, Thozha Pointer (formerly the inherited "HeyClicky"
  ghost-cursor guidance), the speech gate and identity system. The complete
  change history is in this repository's Git log.
- **Consequence:** Thozha as a whole is distributed for **non-commercial use
  only**. Commercial use requires permission from the upstream copyright
  holder or removal of the derived code.

### Bundled model assets

| Asset | License | Notice |
|---|---|---|
| YuNet face detector | MIT | [`models/face/LICENSE-YuNet-MIT.txt`](models/face/LICENSE-YuNet-MIT.txt), [`models/face/NOTICE.md`](models/face/NOTICE.md) |
| SFace face recogniser | Apache-2.0 | [`models/face/LICENSE-SFace-Apache-2.0.txt`](models/face/LICENSE-SFace-Apache-2.0.txt) |
| Hand landmark model | Apache-2.0 | [`models/hands/LICENSE-Apache-2.0.txt`](models/hands/LICENSE-Apache-2.0.txt), [`models/hands/NOTICE.md`](models/hands/NOTICE.md) |
| openWakeWord pretrained `hey_jarvis` model (optional, downloaded on opt-in) | Apache-2.0 (openWakeWord) | The wake phrase is fixed by that pretrained model, which is why the optional wake word is "Hey Jarvis". |

## Reviewed, not copied

These projects informed design decisions; no source was copied. See the
provenance ledger for details: OpenJarvis (Apache-2.0), OpenUltron
(Apache-2.0), Atticus macOS and Atticus Windows (MIT). The Android companion's
pairing protocol identifier `openjarvis-pairing-v1` is kept unchanged for wire
compatibility with already-paired devices.

## Runtime dependencies

Python dependencies are listed in [`requirements.txt`](requirements.txt) and
remain under their own licenses (for example faster-whisper and CTranslate2:
MIT; PyObjC: MIT; PyQt6: GPL-3.0 / commercial, Riverbank Computing).

## AI providers

Conversation uses Google Gemini (Live API); complex background work uses
OpenAI GPT/Codex. Those models are built by Google and OpenAI respectively and
are accessed with the user's own credentials. They are not part of this
repository.
