# Thozha Preview setup — private testing draft

This guide is for a future authorized Preview testing session. The current application is under development and is not a notarized customer release. Do not replace Thozha Personal or copy its credentials or data into Preview.

## Before starting

Use an Apple Silicon Mac running macOS 14 or later; that is the build's declared minimum, not yet a clean-machine compatibility guarantee. You need a network connection and your own supported provider credentials. Provider usage can be billed by the provider. Gemini Live and the reasoning provider are configured separately. Preview may offer development CLI options; their presence is not a statement that personal subscriptions can be resold.

Only use a Preview build supplied through an authorized testing process. A local development signature is not Apple notarization. If macOS blocks or warns about a build, stop and verify its origin with the maintainer; do not bypass system security to make an unverified build run.

## First launch

1. Open the separately named **Thozha Preview** and follow setup. Choose your and the assistant's names and configure a voice if desired.
2. Add a Gemini API key in the Gemini Live step for voice. Select and configure a reasoning provider independently for tasks requiring one. Settings has separate **Conversation** and **Reasoning** sections if you need to revisit them. Preview stores configured keys in its own Keychain service; do not paste keys into chat, issue reports or screenshots.
3. Review each requested macOS permission. Microphone access is needed for live voice; Accessibility is needed for operating and observing supported apps; Automation may be needed for browser or app integration. Grant only the permissions needed for what you intend to test. Permission prompts and application behavior can vary by macOS version.
4. Start voice explicitly using the microphone control. The local microphone test stops an active voice session; it does not send test audio. The diagnostics view displays live counters and errors, which are not by themselves proof that the provider understood speech.
5. For initial tests, use disposable personal documents and non-sensitive content. A visible Pointer or a dispatched action alone does not prove an objective succeeded; check the resulting application state.

Setup can be revisited through **Settings → Profile → Run setup again**. This is intended to retain Preview conversations, memory, keys and skills; verify recovery on the specific candidate before relying on it.

## Troubleshooting and data

- If voice does not start, check the selected input/output devices, the microphone permission, Gemini configuration and the voice status in Settings. A configured but disconnected device should produce an error. Device-change recovery during an active session remains under development.
- If desktop control cannot observe an app, check Accessibility authorization and whether the target app has a usable window. Some browser actions also require Automation permission. Do not test against employer or sensitive applications without authorization.
- If a persistence warning appears, recent changes may not survive a restart. Preserve the Preview data folder before repair. The task retry control is intended for transient write failures; it does not overwrite a file that could not be read.
- Preview data is in `~/Library/Application Support/Thozha Preview`; credentials use its separate Keychain service. Removing the app alone does not necessarily remove those items. The development backup procedure and its plaintext limitations are in [BACKUP.md](BACKUP.md).
- When reporting a problem, include the Preview build identifier, steps, approximate time and redacted diagnostics. Do not include API keys, raw microphone recordings, private conversations or sensitive screen contents.

Current capabilities and setup paths require integrated acceptance before this draft is used for customer distribution.
