# Thozha — Component Licensing Matrix (commercial gate)

Maintainer: Vijay Raghavan P · Audit date: 2026-12-12 · Branch `commercial/foundation` from `78694af`

**Status: NOT commercially cleared.** This is an engineering audit, not legal advice. Before you sell anything, have an Indian IP lawyer review it.

## 1. Code ownership (measured)

How measured: every tracked `.py` file was compared byte-for-byte with the unmodified upstream checkout at `~/Projects/Mark-LVIII-baseline`.

| Category | Python lines | Share |
|---|---|---|
| Identical to Mark LVIII | 10,263 | 10% |
| Mark LVIII file, modified by Vijay | 57,741 | 55% |
| New file, not in Mark LVIII | 36,392 | 35% |
| **Total** | **104,396** | |

Modified upstream files are **derivative works** of CC BY-NC 4.0 code. They can't be sold, however heavily they've been rewritten. New files can be cleared individually, but only if they're actually separable (see §3).

## 2. Component verdicts

| Component | Licence / owner | Commercial use | Action |
|---|---|---|---|
| Mark LVIII (`main.py`, `ui.py`, inherited `core/`, `actions/`, `gui/`, `dashboard/`, `plugins/`) | CC BY-NC 4.0, © FatihMakes | ❌ **Blocked** | Get written commercial permission from FatihMakes, or replace with a clean-room rewrite |
| New Thozha modules (`core/desktop_agent.py`, `core/app_menus.py`, `core/speech_gate.py`, `core/identity.py`, `memory/conversations.py`, `memory/global_context.py`, `gui/island.py`, `gui/ghost_cursor.py`, `gui/cursor_motion.py`) | © Vijay | ⚠️ Owned, but tied to restricted code | Some import inherited helpers (e.g. `core/screenview`, `core/paths`, `memory/private_io`), and all of them run inside the Mark-derived app. Only reusable after the dependency checks in §3. The two `gui/` cursor files are PyQt6 (see below). |
| **Native Thozha Pointer** (`commercial/pointer/`) | © Vijay, Apple frameworks only | ✅ **Candidate: cleared** | Written from `POINTER-SPEC.md` without copying any inherited code. Provenance in `PROVENANCE.md`. |
| PyQt6 6.12.1 | **GPL-3.0** (Riverbank) or commercial licence | ❌ for closed-source sale | Buy a Riverbank commercial licence, or use PySide6 (LGPL), or go native (see ADR-001) |
| Qt 6 runtime (PyQt6-Qt6) | LGPL-3.0 | ⚠️ Allowed with LGPL obligations | Link dynamically, ship the licence, let users swap the library |
| sounddevice, numpy, faster-whisper, ctranslate2, beautifulsoup4, pyobjc, pillow, mss, python-pptx, fastapi, pdfplumber, python-docx, sgp4, openpyxl, tinytuya, ddgs | MIT / BSD / similar permissive | ✅ | Ship their notices |
| google-genai, requests, playwright, opencv-python, cryptography | Apache-2.0 | ✅ | Ship their NOTICE files |
| httpx, psutil, Send2Trash, uvicorn, pynvml, babel, av (Python package) | BSD-3-Clause | ✅ | Ship notices. PyAV wheels bundle **FFmpeg (LGPL/GPL build options)**, so check which build is shipped. |
| yt-dlp | Unlicense | ✅ licence-wise | Downloading from YouTube breaks YouTube's Terms of Service, so **leave it out of the paid product** |
| paho-mqtt | EPL-2.0 or BSD-3 | ✅ (choose BSD) | |
| PyAutoGUI, pyperclip | BSD | ✅ | |
| Wake word "Hey Jarvis" (openWakeWord) | Library Apache-2.0. Pretrained models **CC BY-NC-SA 4.0** | ❌ | Train an original "Hey Thozha" model, or use a commercially licensed engine |
| Face/hand models (`models/face`, `models/hands`) | YuNet MIT, SFace and MediaPipe Apache-2.0 | ✅ | Keep `NOTICE.md`. Not needed for the core product, so drop them to shrink the bundle |
| App icon `macos/Thozha.icns`, `Thozha_1024.png` | Vijay's | ✅ assumed | Confirm it wasn't made from a third-party asset |
| Fonts | macOS system fonts only, none bundled | ✅ | |
| Gemini API (Live + text) | Google API Terms | ✅ with conditions | Customers bring their own key, or use a paid Gemini API account (see BUSINESS.md). Don't use free-tier quota for paid users. |
| OpenAI API (GPT) | OpenAI Business Terms | ✅ with conditions | API key access only |
| **Codex CLI with ChatGPT sign-in** | Covered by the user's ChatGPT subscription terms | ❌ **you can't resell it or share your account** | The commercial edition must use an OpenAI **API key** (the customer's or yours), never your `~/.codex` ChatGPT session. The Codex CLI binary itself is Apache-2.0, so offering it as an option the customer signs into themselves is allowed. |

## 3. Separability checks still to do

These have to pass before any new Thozha module is moved into the commercial tree:
1. It doesn't import any inherited module (directly or indirectly).
2. Its git history shows it was written new, not edited from an upstream file. `git log --follow` checks are listed in `PROVENANCE.md`.
3. It runs inside the commercial runtime, not the PyQt6 app.

The directly-imported dependencies were checked on 2026-12-12. `gui/ghost_cursor.py`, `gui/cursor_motion.py`, `core/app_menus.py`, `core/speech_gate.py`, `core/identity.py` and `memory/global_context.py` import nothing from the project. `core/desktop_agent.py` imports `core/outcome` and `core/ui_observation`, which in turn import `core/screenview`. `memory/conversations.py` imports `core/paths` and `memory/private_io`. Those dependencies still need provenance checks.

## 4. What clears the gate

The commercial gate is closed until **all** of these are done:
- [ ] Every shipped file is either Vijay's own and clean-room, or third-party code with a commercial-compatible licence.
- [ ] No PyQt6 (or a Riverbank commercial licence is held).
- [ ] No openWakeWord pretrained models.
- [ ] No ChatGPT-session Codex use.
- [ ] Third-party notices bundled in the app.
- [ ] Lawyer review done.
