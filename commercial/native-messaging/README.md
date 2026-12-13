# Chrome native messaging bridge (development template)

This is a template only. It is not registered or installed on the MDM-managed development Mac.

`thozha-native-host` accepts Chrome's length-prefixed JSON messages, validates the versioned RPC envelope and method-specific payload, then relays the validated request to a per-user Unix socket at `~/Library/Application Support/Thozha Preview/native-messaging.sock`. The native application must create and own that socket with mode `0600`; the host refuses a missing, symlinked, foreign-owned or group/world-writable socket. Provider credentials never cross the extension bridge.

Pairing is authorized by the native application's explicit Settings UI. The app starts its owner-only socket, displays a single-use eight-digit code for five minutes, and stores paired state. The extension sends that code using `pair`; the host only forwards it. The host itself does not authenticate a caller independently of Chrome's exact `allowed_origins` restriction. Never install a manifest with a wildcard origin or an unauthenticated localhost listener.

To register in an authorized development environment:

1. Build `swift build -c release --product thozha-native-host` from `commercial/app`.
2. Confirm the extension ID from the authorized isolated profile and the absolute path to the verified executable.
3. Run `install_chrome_host.sh <extension-id> <absolute-host-path>`. This registers only the current user's Chrome host directory, requires the exact Chrome ID format, refuses an existing manifest or symlink host, and writes the exact extension origin with mode 0600. Pass a third temporary directory only for offline installer tests.
4. Verify registration using Chrome's supported diagnostics. To remove it, run `uninstall_chrome_host.sh <extension-id> <absolute-host-path>`; removal proceeds only if the manifest exactly matches those values. Neither script changes enterprise policy or installs an extension.

Current protocol version is 1. Requests use `{version,id,method,payload}` and replies echo `version` and `id`, with typed JSON result values or structured `{code,message}` errors. The app server supports pairing, status, poll/complete and task cancellation. Chrome operations are adapted into the shared `ObjectiveEngine`; real Chrome pairing, task execution, cancellation, installation and uninstall acceptance remain unverified on an authorized profile.

## Dia compatibility and acceptance

Dia Native Messaging is runtime-confirmed for the loaded extension ID `pninhcnbaeplbfoojjgdbhhcjbgpafpe`: before registration its popup reported “Specified native messaging host not found”; after registration Dia launched the exact registered host with that extension origin. In this acceptance, Dia used the existing user-level directory `~/Library/Application Support/Google/Chrome/NativeMessagingHosts`; the directory existed and Dia's host process was observed with Dia as its parent. Dia-specific references describe a Dia `User Data/NativeMessagingHosts` fallback when the Chrome directory is unavailable, but that fallback was not tested here.

The Dia installer wrappers reuse the exact-origin Chrome host tooling and require an explicit absolute directory. The accepted manifest allowed only `chrome-extension://pninhcnbaeplbfoojjgdbhhcjbgpafpe/`. The latest isolated Preview and Dia launcher shared a dedicated owner-only data root at `~/Library/Application Support/Thozha Dia Acceptance`; the native host now honors the Preview `THOZHA_PREVIEW_HOME` override while retaining owner/mode checks.

Live acceptance confirmed popup pairing, Preview's “Browser companion connected · Paired” state, a Dia host-process reconnect after forced child-process termination, and active-tab inspection/action on a disposable localhost fixture. The extension's immediate action reply was “Dispatched; unverified”; a fresh inspection independently confirmed the fixture state changed. No live app-originated multi-step task or cancellation could be exercised because this isolated Preview has no reasoning provider configured and no active browser task. The unit and simulated integration suites cover command completion, cancellation and reconnect paths.
