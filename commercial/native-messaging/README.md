# Chrome native messaging bridge (development template)

This is a template only. It is not registered or installed on the MDM-managed development Mac.

`thozha-native-host` accepts Chrome's length-prefixed JSON messages, validates the versioned RPC envelope and method-specific payload, then relays the validated request to a per-user Unix socket at `~/Library/Application Support/Thozha Preview/native-messaging.sock`. The native application must create and own that socket with mode `0600`; the host refuses a missing, symlinked, foreign-owned or group/world-writable socket. Provider credentials never cross the extension bridge.

Pairing is authorized by the native application's explicit Settings UI. The app starts its owner-only socket, displays a single-use eight-digit code for five minutes, and stores paired state. The extension sends that code using `pair`; the host only forwards it. The host itself does not authenticate a caller independently of Chrome's exact `allowed_origins` restriction. Never install a manifest with a wildcard origin or an unauthenticated localhost listener.

To package in an authorized development environment:

1. Build `swift build -c release --product thozha-native-host` from `commercial/app`.
2. Copy this template to the Chrome Native Messaging Hosts directory for the current OS/user, replacing both placeholders with verified absolute values. Do not modify enterprise policy or a managed browser profile.
3. Confirm the extension ID from the built extension and ensure `allowed_origins` contains exactly that ID.
4. Register the host only in an authorized isolated browser profile. Unregister by removing only the per-user host manifest created for this extension.

Current protocol version is 1. Requests use `{version,id,method,payload}` and replies echo `version` and `id`, with typed JSON result values or structured `{code,message}` errors. The app server supports pairing, status, poll/complete and task cancellation. Chrome operations are adapted into the shared `ObjectiveEngine`; real Chrome pairing, task execution, cancellation, installation and uninstall acceptance remain unverified on an authorized profile.
