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
