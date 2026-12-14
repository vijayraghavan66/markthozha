# Thozha Closed Beta Guide

**Distribution is currently blocked.** The current 08482b2 Preview DMG is locally signed without an Apple Developer ID Team ID, and macOS Gatekeeper rejects it. Do not install or distribute this artifact to friends, and do not ask anyone to weaken Gatekeeper. Use this guide only after a Developer ID signed and notarized candidate passes clean-machine acceptance.

## Requirements

- Apple Silicon Mac running macOS 14 or later (the declared target; clean-machine compatibility remains to be verified).
- A Thozha Preview DMG delivered through the approved beta channel, with its expected SHA-256 from that channel.
- A Gemini API key the tester is authorized to use. Provider usage may incur charges. Never paste keys into chat, diagnostics, screenshots, bug reports, or this repository.

## Install and first launch

1. Verify the DMG checksum against the value delivered through the authenticated beta channel. A matching checksum detects accidental changes; it does not prove publisher identity.
2. Mount the DMG, drag **Thozha Preview** to Applications, eject the DMG, then launch it from Applications. If Gatekeeper rejects the app, stop and contact the beta coordinator. Do not use quarantine-removal commands or disable Gatekeeper.
3. Complete setup with a disposable beta identity. Configure Gemini in the app's settings; Live voice and reasoning use the configured Gemini service. Key validation contacts the provider. A failed validation should not be worked around by disabling checks.
4. Grant Accessibility only if testing supported-app control. Grant Screen Recording only for explicitly requested visual understanding. Grant Microphone only for live voice. Denial should leave unrelated app functions available and show the matching permission guidance.
5. Start listening explicitly. Wake-word and push-to-talk modes restrict tool execution as described in Settings. Keep private or employer apps and data outside acceptance tasks.

## Browser companion

The companion is optional and must be installed only in a personally owned or explicitly authorized browser profile. The current source is an unpacked v0.1.6 extension and has no controlled public signing key; no signed beta extension package is currently available. Once one is supplied through an approved beta channel, pair it from Settings → Browser companion and grant only the specific site permission needed. Tab listing is optional. Do not grant broad access, use Incognito, or test against employer, financial, health, authentication, or private-message pages. A dispatched browser action is not proof of success; verify the resulting fixture or page state independently.

## Codex CLI

Coding-agent execution is optional. It is available only when the tester has independently installed and authenticated Codex CLI and selected the supported workspace. Keep projects in the app-approved workspace. Thozha does not accept provider credentials in prompts. Claude Code CLI remains disabled until equivalent enforced filesystem and network containment exists.

## Reporting a problem

Record the Preview build identifier, the expected behavior, concise reproduction steps, approximate local time, and the final visible result. In Settings → Diagnostics, choose **Export sanitized traces** and review the export before sharing. The sanitized export omits conversation IDs, app/window names, objectives, target labels and page content. Never send API keys, raw audio, screenshots, private conversations, source/client files, or unreviewed detailed traces.

## Uninstall and data

Quit Preview and move only **Thozha Preview.app** to Trash. This does not remove Preview data in `~/Library/Application Support/Thozha Preview` or its Keychain service. Back up or separately review that Preview-only data before erasing it. Do not remove the Personal Thozha app, its data, unrelated Keychain entries, or system permissions.

## Current limitations

- The current 08482b2 DMG has not passed Gatekeeper and must not be distributed.
- Fresh-profile onboarding, permission-denied flows, all Settings runtime effects, live Gemini page actions, human multilingual voice, physical Dynamic Island appearance, and multi-day stability are not fully accepted.
- The current verified signing identity is local, without Apple Team ID or notarization. Production licensing, legal/IP clearance, payment and public-launch authorization are separate gates.
